import logging
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))  # 复用 media_catalog / resume_store

import uvicorn


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    host = os.environ.get("HLS_HOST", "127.0.0.1")
    if host not in {"127.0.0.1", "localhost", "::1"} and not os.environ.get("HLS_TOKEN"):
        sys.exit("对局域网开放时必须设置 HLS_TOKEN 访问令牌。")
    uvicorn.run("server.main:app", host=host, port=int(os.environ.get("HLS_PORT", "8765")))


if __name__ == "__main__":
    main()
