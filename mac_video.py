"""在 macOS 的 Qt 播放区域内渲染 libmpv 视频。"""
import ctypes as C
import os
from pathlib import Path

from PySide6.QtCore import Qt, Signal
from PySide6.QtGui import QSurfaceFormat
from PySide6.QtOpenGLWidgets import QOpenGLWidget
from PySide6.QtQuick import QQuickWindow, QSGRendererInterface


Callback = C.CFUNCTYPE(None, C.c_void_p)
GetProcAddress = C.CFUNCTYPE(C.c_void_p, C.c_void_p, C.c_char_p)


class RenderParam(C.Structure):
    _fields_ = [("type", C.c_int), ("data", C.c_void_p)]


class OpenGLInit(C.Structure):
    _fields_ = [("get_proc_address", GetProcAddress), ("context", C.c_void_p)]


class OpenGLFBO(C.Structure):
    _fields_ = [(name, C.c_int) for name in ("fbo", "width", "height", "format")]


def render_param(kind, value):
    """建立 libmpv 可读取的参数，保留字段所引用的对象。"""
    return RenderParam(kind, C.cast(C.pointer(value), C.c_void_p))


def load_libmpv():
    """从 Homebrew 查找与当前进程架构一致的播放库。"""
    candidates = [
        Path("/opt/homebrew/opt/mpv/lib/libmpv.2.dylib"),
        Path("/usr/local/opt/mpv/lib/libmpv.2.dylib"),
        Path("/opt/local/lib/libmpv.2.dylib"),
    ]
    if override := os.environ.get("ATP_LIBMPV"):
        candidates.insert(0, Path(override))
    for path in candidates:
        if path.is_file():
            try:
                lib = C.CDLL(os.fspath(path))
            except OSError:
                continue
            break
    else:
        raise OSError("无法加载 libmpv 播放组件。请在终端运行 brew install mpv。")

    signatures = {
        "mpv_create": (C.c_void_p, ()),
        "mpv_set_option_string": (C.c_int, (C.c_void_p, C.c_char_p, C.c_char_p)),
        "mpv_initialize": (C.c_int, (C.c_void_p,)),
        "mpv_terminate_destroy": (None, (C.c_void_p,)),
        "mpv_error_string": (C.c_char_p, (C.c_int,)),
        "mpv_render_context_create": (C.c_int, (C.POINTER(C.c_void_p), C.c_void_p, C.POINTER(RenderParam))),
        "mpv_render_context_set_update_callback": (None, (C.c_void_p, Callback, C.c_void_p)),
        "mpv_render_context_render": (C.c_int, (C.c_void_p, C.POINTER(RenderParam))),
        "mpv_render_context_free": (None, (C.c_void_p,)),
    }
    for name, (restype, argtypes) in signatures.items():
        method = getattr(lib, name)
        method.restype = restype
        method.argtypes = argtypes
    return lib


def configure_graphics():
    """在创建 QApplication 前统一 WebEngine 和视频控件的 OpenGL 配置。"""
    fmt = QSurfaceFormat()
    fmt.setVersion(3, 2)
    fmt.setProfile(QSurfaceFormat.OpenGLContextProfile.CoreProfile)
    QSurfaceFormat.setDefaultFormat(fmt)
    QQuickWindow.setGraphicsApi(QSGRendererInterface.GraphicsApi.OpenGL)


class MacVideo(QOpenGLWidget):
    """用 libmpv 绘制视频，播放指令仍通过 mpv 的本机套接字发送。"""

    frame_ready = Signal()

    def __init__(self):
        super().__init__()
        self.lib = None
        self.handle = None
        self.renderer = C.c_void_p()
        self.gl = C.CDLL("/System/Library/Frameworks/OpenGL.framework/OpenGL")
        self.resolve_symbol = GetProcAddress(self._resolve)
        self.notify_frame = Callback(lambda _: self.frame_ready.emit())
        self.frame_ready.connect(self.update, Qt.ConnectionType.QueuedConnection)
        self.setMouseTracking(True)

    def start(self, socket_path: str):
        """首次播放时初始化 libmpv 和当前 Qt 渲染区域。"""
        if self.handle:
            return
        if not self.isValid():
            raise RuntimeError("无法创建 macOS 视频显示区域，请返回片库后重试。")
        self.lib = load_libmpv()
        self.handle = self.lib.mpv_create()
        if not self.handle:
            raise RuntimeError("无法初始化 libmpv。")
        try:
            options = {
                "vo": "libmpv", "config": "no", "terminal": "no", "idle": "yes",
                "hwdec": "auto-safe",
                "vd-lavc-threads": "4",
                "cache": "yes", "cache-on-disk": "no",
                "demuxer-max-bytes": "24MiB",
                "demuxer-max-back-bytes": "4MiB",
                "demuxer-readahead-secs": "15",
                "demuxer-donate-buffer": "no",
                "ytdl": "no", "tls-verify": "yes", "network-timeout": "12", "volume": "50",
                "input-ipc-server": socket_path,
            }
            for name, value in options.items():
                self._check(self.lib.mpv_set_option_string(self.handle, name.encode(), value.encode()))
            self._check(self.lib.mpv_initialize(self.handle))
            self._create_renderer()
        except (OSError, RuntimeError):
            self.shutdown()
            raise
        self.update()

    def _create_renderer(self):
        self.makeCurrent()
        try:
            api = C.c_char_p(b"opengl")
            init = OpenGLInit(self.resolve_symbol, None)
            params = (RenderParam * 3)(RenderParam(1, C.cast(api, C.c_void_p)), render_param(2, init), RenderParam())
            self._check(self.lib.mpv_render_context_create(C.byref(self.renderer), self.handle, params))
            self.lib.mpv_render_context_set_update_callback(self.renderer, self.notify_frame, None)
        finally:
            self.doneCurrent()

    def _resolve(self, _, name):
        function = getattr(self.gl, name.decode("ascii"), None)
        return C.cast(function, C.c_void_p).value if function else None

    def _check(self, status):
        if status < 0:
            message = self.lib.mpv_error_string(status).decode()
            raise RuntimeError(f"libmpv 初始化失败（{message}）。")

    def paintGL(self):
        """按屏幕缩放比例渲染到 Qt 提供的帧缓冲。"""
        if not self.renderer:
            gl = self.context().functions()
            gl.glClearColor(0.027, 0.031, 0.043, 1.0)
            gl.glClear(0x4000)
            return
        scale = self.devicePixelRatioF()
        fbo = OpenGLFBO(self.defaultFramebufferObject(), round(self.width() * scale), round(self.height() * scale), 0)
        flip = C.c_int(1)
        params = (RenderParam * 3)(render_param(3, fbo), render_param(4, flip), RenderParam())
        self.lib.mpv_render_context_render(self.renderer, params)

    def shutdown(self):
        """关闭或退回片库时先停渲染和回调，再彻底释放播放实例与显存缓冲。"""
        if self.renderer:
            valid = self.isValid()
            if valid:
                self.makeCurrent()
            self.lib.mpv_render_context_set_update_callback(self.renderer, Callback(), None)
            self.lib.mpv_render_context_free(self.renderer)
            self.renderer = C.c_void_p()
            if valid:
                self.doneCurrent()
        if self.handle:
            self.lib.mpv_terminate_destroy(self.handle)
            self.handle = None
