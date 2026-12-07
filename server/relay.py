"""同源 HLS 中继：解决片源 CDN 不返回 CORS 头导致浏览器无法用 hls.js 播放的问题。

安全边界：只转发「由本服务改写播放清单时签名过」的地址（HMAC），因此不是开放代理；
不伪造 Referer / Cookie 等请求头，只做跨域中转。
"""
import hashlib
import hmac
import re
import secrets
from pathlib import Path
from urllib.parse import quote, urljoin, urlsplit

import httpx
from fastapi import HTTPException
from fastapi.responses import Response, StreamingResponse
from starlette.background import BackgroundTask

PLAYLIST_LIMIT = 5_000_000
URI_ATTR = re.compile(r'URI="([^"]+)"')
PASS_HEADERS = ("content-type", "content-length", "content-range", "accept-ranges", "cache-control", "last-modified", "etag")


class Relay:
    def __init__(self, data_dir: Path):
        key_file = data_dir / "relay.key"
        if not key_file.is_file():
            key_file.write_bytes(secrets.token_bytes(32))
        self.key = key_file.read_bytes()
        self.client = httpx.AsyncClient(
            follow_redirects=True, timeout=httpx.Timeout(15, connect=8),
            limits=httpx.Limits(max_connections=64, max_keepalive_connections=16),
            headers={"User-Agent": "HLS-Library/1.0"},
        )

    def sign(self, url: str) -> str:
        return hmac.new(self.key, url.encode(), hashlib.sha256).hexdigest()[:32]

    def link(self, url: str) -> str:
        return f"/api/relay?u={quote(url, safe='')}&s={self.sign(url)}"

    def verify(self, url: str, signature: str):
        if not hmac.compare_digest(self.sign(url), signature):
            raise HTTPException(403, "签名无效")
        if urlsplit(url).scheme not in {"http", "https"}:
            raise HTTPException(400, "仅支持 HTTP(S) 地址")

    def rewrite(self, body: str, base: str) -> str:
        out = []
        for line in body.splitlines():
            stripped = line.strip()
            if stripped and not stripped.startswith("#"):
                out.append(self.link(urljoin(base, stripped)))
            elif stripped.startswith("#EXT") and 'URI="' in stripped:
                out.append(URI_ATTR.sub(lambda m: f'URI="{self.link(urljoin(base, m[1]))}"', line))
            else:
                out.append(line)
        return "\n".join(out) + "\n"

    async def fetch(self, url: str, range_header: str | None = None):
        headers = {"Range": range_header} if range_header else {}
        request = self.client.build_request("GET", url, headers=headers)
        try:
            upstream = await self.client.send(request, stream=True)
        except httpx.HTTPError as exc:
            raise HTTPException(502, "片源连接失败") from exc
        if upstream.status_code >= 400:
            await upstream.aclose()
            raise HTTPException(upstream.status_code if upstream.status_code in {403, 404, 410} else 502, "片源返回错误")

        content_type = upstream.headers.get("content-type", "").lower()
        is_playlist = "mpegurl" in content_type or str(upstream.url).split("?")[0].lower().endswith(".m3u8")
        if is_playlist:
            chunks, size = [], 0
            async for chunk in upstream.aiter_bytes():
                size += len(chunk)
                if size > PLAYLIST_LIMIT:
                    await upstream.aclose()
                    raise HTTPException(502, "播放清单过大")
                chunks.append(chunk)
            await upstream.aclose()
            text = b"".join(chunks).decode("utf-8", errors="replace")
            if text.lstrip("﻿").startswith("#EXTM3U"):
                return Response(self.rewrite(text, str(upstream.url)), media_type="application/vnd.apple.mpegurl",
                                headers={"Cache-Control": "no-cache"})
            return Response(b"".join(chunks), media_type=content_type or "application/octet-stream")

        headers = {k: v for k, v in upstream.headers.items() if k.lower() in PASS_HEADERS}
        return StreamingResponse(upstream.aiter_raw(), status_code=upstream.status_code, headers=headers,
                                 background=BackgroundTask(upstream.aclose))

    async def close(self):
        await self.client.aclose()

