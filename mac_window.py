"""macOS 原生窗口沉浸式标题栏与深色外观控制。

通过 macOS 系统自带的 Objective-C 运行时（libobjc + AppKit）为 Qt 窗口启用：
- FullSizeContentView + 透明标题栏 + 隐藏默认标题文字与底部分隔线；
- Unified 统一工具栏（52px），使红黄绿交通灯自然垂直居中融入顶部导航栏；
- 强制深色外观（NSAppearanceNameDarkAqua）与纯黑底色（#08090b），避免浅色系统主题下出现浅灰边框或闪白。
"""
import ctypes as C
import logging
import sys

log = logging.getLogger("hls.mac_window")

_NS_FULL_SIZE_CONTENT_VIEW = 1 << 15
_NS_WINDOW_TITLE_HIDDEN = 1
_NS_TITLEBAR_SEPARATOR_NONE = 1
_NS_TOOLBAR_STYLE_UNIFIED = 3
_TOOLBAR_IDENTIFIER = b"ATPMacImmersiveToolbar"

_objc = None
_msg_send_addr = 0


def _runtime():
    global _objc, _msg_send_addr
    if _objc is None:
        _objc = C.CDLL("/usr/lib/libobjc.A.dylib")
        C.CDLL("/System/Library/Frameworks/AppKit.framework/AppKit")
        _objc.sel_registerName.restype = C.c_void_p
        _objc.sel_registerName.argtypes = [C.c_char_p]
        _objc.objc_getClass.restype = C.c_void_p
        _objc.objc_getClass.argtypes = [C.c_char_p]
        _msg_send_addr = C.cast(_objc.objc_msgSend, C.c_void_p).value
    return _objc, _msg_send_addr


def _sel(name: bytes):
    objc, _ = _runtime()
    return objc.sel_registerName(name)


def _send(obj, sel_name: bytes, restype=C.c_void_p, argtypes=(), *args):
    _, msg_addr = _runtime()
    fn = C.CFUNCTYPE(restype, C.c_void_p, C.c_void_p, *argtypes)(msg_addr)
    return fn(obj, _sel(sel_name), *args)


def _ns_window_for(widget):
    if sys.platform != "darwin" or widget is None:
        return None
    ns_view = int(widget.winId())
    if not ns_view:
        return None
    return _send(ns_view, b"window", C.c_void_p)


def _ns_string(text: bytes):
    objc, _ = _runtime()
    cls = objc.objc_getClass(b"NSString")
    return _send(cls, b"stringWithUTF8String:", C.c_void_p, (C.c_char_p,), text)


def _apply_dark_appearance(ns_win):
    objc, _ = _runtime()
    appearance_cls = objc.objc_getClass(b"NSAppearance")
    if appearance_cls:
        dark = _send(
            appearance_cls, b"appearanceNamed:", C.c_void_p, (C.c_void_p,),
            _ns_string(b"NSAppearanceNameDarkAqua"),
        )
        if dark:
            _send(ns_win, b"setAppearance:", None, (C.c_void_p,), dark)
    color_cls = objc.objc_getClass(b"NSColor")
    if color_cls:
        bg = _send(
            color_cls, b"colorWithSRGBRed:green:blue:alpha:", C.c_void_p,
            (C.c_double, C.c_double, C.c_double, C.c_double),
            8.0 / 255.0, 9.0 / 255.0, 11.0 / 255.0, 1.0,
        )
        if bg:
            _send(ns_win, b"setBackgroundColor:", None, (C.c_void_p,), bg)


def apply_immersive_titlebar(widget, *, unified_toolbar: bool = True) -> bool:
    """将 macOS 窗口标题栏转为全尺寸透明沉浸样式，幂等可重复调用。"""
    if sys.platform != "darwin":
        return False
    try:
        ns_win = _ns_window_for(widget)
        if not ns_win:
            return False
        _apply_dark_appearance(ns_win)
        mask = _send(ns_win, b"styleMask", C.c_ulong)
        if not (mask & _NS_FULL_SIZE_CONTENT_VIEW):
            _send(ns_win, b"setStyleMask:", None, (C.c_ulong,), mask | _NS_FULL_SIZE_CONTENT_VIEW)
        _send(ns_win, b"setTitlebarAppearsTransparent:", None, (C.c_bool,), True)
        _send(ns_win, b"setTitleVisibility:", None, (C.c_long,), _NS_WINDOW_TITLE_HIDDEN)
        if _send(ns_win, b"respondsToSelector:", C.c_bool, (C.c_void_p,), _sel(b"setTitlebarSeparatorStyle:")):
            _send(ns_win, b"setTitlebarSeparatorStyle:", None, (C.c_long,), _NS_TITLEBAR_SEPARATOR_NONE)

        if unified_toolbar:
            existing = _send(ns_win, b"toolbar", C.c_void_p)
            if not existing:
                objc, _ = _runtime()
                toolbar_cls = objc.objc_getClass(b"NSToolbar")
                if toolbar_cls:
                    tb = _send(toolbar_cls, b"alloc", C.c_void_p)
                    tb = _send(tb, b"initWithIdentifier:", C.c_void_p, (C.c_void_p,), _ns_string(_TOOLBAR_IDENTIFIER))
                    if tb:
                        _send(tb, b"setShowsBaselineSeparator:", None, (C.c_bool,), False)
                        _send(ns_win, b"setToolbar:", None, (C.c_void_p,), tb)
                        _send(tb, b"release", None)
            if _send(ns_win, b"respondsToSelector:", C.c_bool, (C.c_void_p,), _sel(b"setToolbarStyle:")):
                _send(ns_win, b"setToolbarStyle:", None, (C.c_long,), _NS_TOOLBAR_STYLE_UNIFIED)
        return True
    except Exception as exc:
        log.warning("配置 macOS 沉浸式标题栏失败: %r", exc)
        return False


def set_fullscreen_chrome(widget, fullscreen: bool) -> bool:
    """全屏时卸下空 NSToolbar 以消除顶部残余玻璃条，退出全屏后恢复沉浸式统一工具栏。"""
    if sys.platform != "darwin":
        return False
    try:
        ns_win = _ns_window_for(widget)
        if not ns_win:
            return False
        if fullscreen:
            if _send(ns_win, b"toolbar", C.c_void_p):
                _send(ns_win, b"setToolbar:", None, (C.c_void_p,), None)
            _apply_dark_appearance(ns_win)
            _send(ns_win, b"setTitlebarAppearsTransparent:", None, (C.c_bool,), True)
            _send(ns_win, b"setTitleVisibility:", None, (C.c_long,), _NS_WINDOW_TITLE_HIDDEN)
            return True
        return apply_immersive_titlebar(widget, unified_toolbar=True)
    except Exception as exc:
        log.warning("切换 macOS 全屏标题栏状态失败: %r", exc)
        return False


def set_traffic_lights_visible(widget, visible: bool) -> bool:
    """窗口模式播放隐藏上下控制栏时同步隐藏/显示红黄绿窗口按钮，保持纯粹观影视野。"""
    if sys.platform != "darwin":
        return False
    try:
        ns_win = _ns_window_for(widget)
        if not ns_win:
            return False
        hidden = not bool(visible)
        for btn_idx in (0, 1, 2):  # NSWindowCloseButton / MiniaturizeButton / ZoomButton
            btn = _send(ns_win, b"standardWindowButton:", C.c_void_p, (C.c_ulong,), btn_idx)
            if btn:
                _send(btn, b"setHidden:", None, (C.c_bool,), hidden)
        return True
    except Exception as exc:
        log.warning("切换 macOS 交通灯显隐失败: %r", exc)
        return False


def apply_dark_titlebar(widget) -> bool:
    """为次级弹窗（如下载面板）启用深色标题栏，与主窗口保持一致。"""
    if sys.platform != "darwin":
        return False
    try:
        ns_win = _ns_window_for(widget)
        if not ns_win:
            return False
        _apply_dark_appearance(ns_win)
        return True
    except Exception as exc:
        log.warning("配置 macOS 深色弹窗外观失败: %r", exc)
        return False


def start_window_drag(widget) -> bool:
    """在自定义顶栏空白处按下鼠标左键时启动系统窗口拖动。"""
    if sys.platform != "darwin" or widget is None:
        return False
    try:
        handle = widget.windowHandle()
        if handle is not None and handle.startSystemMove():
            return True
        objc, _ = _runtime()
        ns_win = _ns_window_for(widget)
        app_cls = objc.objc_getClass(b"NSApplication")
        if not ns_win or not app_cls:
            return False
        ns_app = _send(app_cls, b"sharedApplication", C.c_void_p)
        event = _send(ns_app, b"currentEvent", C.c_void_p) if ns_app else None
        if event:
            _send(ns_win, b"performWindowDragWithEvent:", None, (C.c_void_p,), event)
            return True
        return False
    except Exception as exc:
        log.warning("启动 macOS 窗口拖动失败: %r", exc)
        return False


def perform_window_zoom(widget) -> bool:
    """响应双击顶栏空白区域，按 macOS 系统习惯缩放窗口。"""
    if sys.platform != "darwin":
        return False
    try:
        ns_win = _ns_window_for(widget)
        if not ns_win:
            return False
        _send(ns_win, b"performZoom:", None, (C.c_void_p,), None)
        return True
    except Exception as exc:
        log.warning("触发 macOS 窗口缩放失败: %r", exc)
        return False
