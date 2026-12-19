#!/usr/bin/env python3
"""Auto-clear stuck Wine InputOnly clip_window overlays after VNC chart drags/resizes.

Wine's explorer.exe creates a 1920x1080 InputOnly OverrideRedirect clip_window
during resize/capture operations; over x11vnc + Xvfb it can remain mapped after
the mouse button is released and swallow every subsequent click on MT5.
This lightweight guard polls every 0.4s when no mouse button is held down and
unmaps/shrinks any large InputOnly OverrideRedirect overlay stuck for >=2 ticks.
"""
from __future__ import annotations

import ctypes
import os
import signal
import sys
import time


class XWindowAttributes(ctypes.Structure):
    _fields_ = [
        ("x", ctypes.c_int),
        ("y", ctypes.c_int),
        ("width", ctypes.c_int),
        ("height", ctypes.c_int),
        ("border_width", ctypes.c_int),
        ("depth", ctypes.c_int),
        ("visual", ctypes.c_void_p),
        ("root", ctypes.c_ulong),
        ("c_class", ctypes.c_int),
        ("bit_gravity", ctypes.c_int),
        ("win_gravity", ctypes.c_int),
        ("backing_store", ctypes.c_int),
        ("backing_planes", ctypes.c_ulong),
        ("backing_pixel", ctypes.c_ulong),
        ("save_under", ctypes.c_int),
        ("colormap", ctypes.c_ulong),
        ("map_installed", ctypes.c_int),
        ("map_state", ctypes.c_int),
        ("all_event_masks", ctypes.c_long),
        ("your_event_mask", ctypes.c_long),
        ("do_not_propagate_mask", ctypes.c_long),
        ("override_redirect", ctypes.c_int),
        ("screen", ctypes.c_void_p),
    ]


_RUNNING = True
_ERROR_HANDLER_TYPE = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)


def _handle_sig(_signum: int, _frame: object) -> None:
    global _RUNNING
    _RUNNING = False


@_ERROR_HANDLER_TYPE
def _ignore_x11_error(_dpy: int, _err: int) -> int:
    return 0


def _load_x11():
    x11 = ctypes.CDLL("libX11.so.6")
    x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
    x11.XOpenDisplay.restype = ctypes.c_void_p
    x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
    x11.XCloseDisplay.restype = ctypes.c_int
    x11.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
    x11.XDefaultRootWindow.restype = ctypes.c_ulong
    x11.XQueryPointer.argtypes = [
        ctypes.c_void_p,
        ctypes.c_ulong,
        ctypes.POINTER(ctypes.c_ulong),
        ctypes.POINTER(ctypes.c_ulong),
        ctypes.POINTER(ctypes.c_int),
        ctypes.POINTER(ctypes.c_int),
        ctypes.POINTER(ctypes.c_int),
        ctypes.POINTER(ctypes.c_int),
        ctypes.POINTER(ctypes.c_uint),
    ]
    x11.XQueryPointer.restype = ctypes.c_int
    x11.XQueryTree.argtypes = [
        ctypes.c_void_p,
        ctypes.c_ulong,
        ctypes.POINTER(ctypes.c_ulong),
        ctypes.POINTER(ctypes.c_ulong),
        ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)),
        ctypes.POINTER(ctypes.c_uint),
    ]
    x11.XQueryTree.restype = ctypes.c_int
    x11.XGetWindowAttributes.argtypes = [
        ctypes.c_void_p,
        ctypes.c_ulong,
        ctypes.POINTER(XWindowAttributes),
    ]
    x11.XGetWindowAttributes.restype = ctypes.c_int
    x11.XUnmapWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
    x11.XUnmapWindow.restype = ctypes.c_int
    x11.XResizeWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_uint, ctypes.c_uint]
    x11.XResizeWindow.restype = ctypes.c_int
    x11.XFlush.argtypes = [ctypes.c_void_p]
    x11.XFlush.restype = ctypes.c_int
    x11.XFree.argtypes = [ctypes.c_void_p]
    x11.XFree.restype = ctypes.c_int
    x11.XSetErrorHandler.argtypes = [_ERROR_HANDLER_TYPE]
    x11.XSetErrorHandler.restype = ctypes.c_void_p
    return x11


def main() -> int:
    signal.signal(signal.SIGTERM, _handle_sig)
    signal.signal(signal.SIGINT, _handle_sig)

    display_name = os.environ.get("DISPLAY", ":99").encode("utf-8")
    x11 = _load_x11()
    x11.XSetErrorHandler(_ignore_x11_error)

    dpy = None
    for _ in range(10):
        dpy = x11.XOpenDisplay(display_name)
        if dpy:
            break
        if not _RUNNING:
            return 0
        time.sleep(0.5)
    if not dpy:
        print(f"[vnc_unstick_guard] failed to open X display {display_name.decode()}", file=sys.stderr, flush=True)
        return 1

    root = x11.XDefaultRootWindow(dpy)
    stuck_seen: dict[int, int] = {}

    root_ret = ctypes.c_ulong()
    child_ret = ctypes.c_ulong()
    rx = ctypes.c_int()
    ry = ctypes.c_int()
    wx = ctypes.c_int()
    wy = ctypes.c_int()
    mask = ctypes.c_uint()

    tree_root = ctypes.c_ulong()
    tree_parent = ctypes.c_ulong()
    children_ptr = ctypes.POINTER(ctypes.c_ulong)()
    n_children = ctypes.c_uint()
    attrs = XWindowAttributes()

    try:
        while _RUNNING:
            time.sleep(0.4)
            if not _RUNNING:
                break

            ok_ptr = x11.XQueryPointer(
                dpy, root,
                ctypes.byref(root_ret), ctypes.byref(child_ret),
                ctypes.byref(rx), ctypes.byref(ry),
                ctypes.byref(wx), ctypes.byref(wy),
                ctypes.byref(mask),
            )
            # Do not interfere while any mouse button (Button1/2/3 = 0x100|0x200|0x400) is held down
            if ok_ptr and (mask.value & 0x700) != 0:
                stuck_seen.clear()
                continue

            if not x11.XQueryTree(
                dpy, root,
                ctypes.byref(tree_root), ctypes.byref(tree_parent),
                ctypes.byref(children_ptr), ctypes.byref(n_children),
            ):
                continue

            matched_now: set[int] = set()
            try:
                for i in range(n_children.value):
                    w = int(children_ptr[i])
                    if not x11.XGetWindowAttributes(dpy, w, ctypes.byref(attrs)):
                        continue
                    # InputOnly (c_class == 2), IsViewable (map_state == 2), OverrideRedirect, >= 1000x600
                    if (
                        attrs.c_class == 2
                        and attrs.map_state == 2
                        and attrs.override_redirect != 0
                        and attrs.width >= 1000
                        and attrs.height >= 600
                    ):
                        matched_now.add(w)
                        stuck_seen[w] = stuck_seen.get(w, 0) + 1
                        if stuck_seen[w] >= 2:
                            w_px, h_px = attrs.width, attrs.height
                            x11.XUnmapWindow(dpy, w)
                            x11.XResizeWindow(dpy, w, 1, 1)
                            x11.XFlush(dpy)
                            print(
                                f"[vnc_unstick_guard] cleared stuck Wine InputOnly overlay 0x{w:x} ({w_px}x{h_px})",
                                flush=True,
                            )
                            stuck_seen[w] = 0
            finally:
                if children_ptr:
                    x11.XFree(children_ptr)
                    children_ptr = ctypes.POINTER(ctypes.c_ulong)()

            for stale in list(stuck_seen.keys()):
                if stale not in matched_now:
                    del stuck_seen[stale]
    finally:
        x11.XCloseDisplay(dpy)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
