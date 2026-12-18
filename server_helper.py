"""macOS 原生外壳专用的无界面后端启动器。

仅启动 FastAPI + Uvicorn（127.0.0.1 随机端口 + Bearer Token），不引入任何 Qt / PySide6 依赖。
服务就绪后向标准输出打印单行 JSON 握手信息，并在父进程断开 stdin 时自动退出，杜绝残留进程。
"""
import json
import logging
import os
import secrets
import socket
import sys
import threading
import time

from atp_config import DATA


def _watch_parent(server) -> None:
    """父进程退出或关闭 stdin 管道后，立即触发本机后端优雅停机。"""
    initial_ppid = os.getppid()
    try:
        while True:
            chunk = sys.stdin.buffer.read(1)
            if not chunk:
                break
    except OSError:
        pass
    finally:
        if os.getppid() != initial_ppid or True:
            server.should_exit = True


def _announce_ready(server, port: int) -> None:
    """等待 uvicorn 真正开始监听后，向父进程输出握手信息。"""
    deadline = time.monotonic() + 15.0
    while not server.started and not server.should_exit and time.monotonic() < deadline:
        time.sleep(0.02)
    if server.started:
        sys.stdout.write(json.dumps({"port": port, "pid": os.getpid()}) + "\n")
        sys.stdout.flush()


def main() -> int:
    DATA.mkdir(parents=True, exist_ok=True)
    os.environ.setdefault("HLS_DATA_DIR", str(DATA))
    # 禁用 pypinyin 约 45 MB 的短语词典内存常驻，保留单字全拼/首字母匹配能力
    os.environ.setdefault("PYPINYIN_NO_PHRASES", "true")
    if not os.environ.get("HLS_TOKEN"):
        os.environ["HLS_TOKEN"] = secrets.token_urlsafe(32)

    logging.basicConfig(
        filename=DATA / "app.log",
        level=logging.INFO,
        encoding="utf-8",
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    logging.getLogger("httpx").setLevel(logging.WARNING)
    logging.getLogger("httpcore").setLevel(logging.WARNING)

    import uvicorn
    from server.main import app

    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]

    config = uvicorn.Config(app, log_config=None, log_level="warning", lifespan="on")
    server = uvicorn.Server(config)

    threading.Thread(target=_announce_ready, args=(server, port), name="ready-announce", daemon=True).start()
    if os.environ.get("ATP_WATCH_STDIN", "1") != "0":
        threading.Thread(target=_watch_parent, args=(server,), name="parent-watch", daemon=True).start()

    try:
        server.run(sockets=[sock])
    finally:
        sock.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
