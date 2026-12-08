#!/usr/bin/env python3
"""A minimal StatusNotifierWatcher: stands in for a tray host where the container has none.

It owns org.kde.StatusNotifierWatcher, announces a host, and when an item registers it reads the item's
properties (what a real tray would draw) and appends them to the log file given as argv[1].
It proves the app registers a StatusNotifierItem with a pixmap icon and a menu; it does not draw anything.
"""
import sys
from gi.repository import Gio, GLib

LOG = sys.argv[1]
XML = """
<node>
 <interface name="org.kde.StatusNotifierWatcher">
  <method name="RegisterStatusNotifierItem"><arg type="s" direction="in" name="service"/></method>
  <method name="RegisterStatusNotifierHost"><arg type="s" direction="in" name="service"/></method>
  <property name="RegisteredStatusNotifierItems" type="as" access="read"/>
  <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
  <property name="ProtocolVersion" type="i" access="read"/>
  <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal>
  <signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
  <signal name="StatusNotifierHostRegistered"/>
 </interface>
</node>"""

items = []


def log(line):
    with open(LOG, "a") as f:
        f.write(line + "\n")


def describe(conn, service, path):
    try:
        reply = conn.call_sync(service, path, "org.freedesktop.DBus.Properties", "GetAll",
                               GLib.Variant("(s)", ("org.kde.StatusNotifierItem",)), None,
                               Gio.DBusCallFlags.NONE, 3000, None)
        props = reply.unpack()[0]
        icon = props.get("IconPixmap") or []
        sizes = ",".join("%dx%d" % (w, h) for (w, h, _) in icon)
        log("item %s%s Id=%s Title=%s Category=%s Status=%s Menu=%s IconPixmap=[%s]" % (
            service, path, props.get("Id"), props.get("Title"), props.get("Category"),
            props.get("Status"), props.get("Menu"), sizes))
    except Exception as e:  # noqa: BLE001
        log("item %s%s: could not read properties: %s" % (service, path, e))


def on_call(conn, sender, path, iface, method, params, invocation):
    if method == "RegisterStatusNotifierItem":
        arg = params.unpack()[0]
        service, ipath = (sender, arg) if arg.startswith("/") else (arg, "/StatusNotifierItem")
        items.append(arg)
        log("registered %s (sender %s)" % (arg, sender))
        invocation.return_value(None)
        conn.emit_signal(None, "/StatusNotifierWatcher", "org.kde.StatusNotifierWatcher",
                         "StatusNotifierItemRegistered", GLib.Variant("(s)", (arg,)))
        GLib.timeout_add(300, lambda: describe(conn, service, ipath) and False)
    else:
        invocation.return_value(None)


def on_get(conn, sender, path, iface, prop):
    return {"RegisteredStatusNotifierItems": GLib.Variant("as", items),
            "IsStatusNotifierHostRegistered": GLib.Variant("b", True),
            "ProtocolVersion": GLib.Variant("i", 0)}[prop]


def on_bus(conn, name):
    node = Gio.DBusNodeInfo.new_for_xml(XML)
    conn.register_object("/StatusNotifierWatcher", node.interfaces[0], on_call, on_get, None)
    log("watcher up")


Gio.bus_own_name(Gio.BusType.SESSION, "org.kde.StatusNotifierWatcher", Gio.BusNameOwnerFlags.NONE,
                 on_bus, None, lambda c, n: log("lost name"))
GLib.MainLoop().run()
