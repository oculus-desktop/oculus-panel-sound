/*
 * SPDX-License-Identifier: GPL-2.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/*
 * A bus of the test process's own, so that nothing on the computer's buses is asked or told anything. Granite
 * wants a desktop portal to say whether dark style is preferred, so there is one, answering "no preference".
 */
namespace PrivateBus {
    /* Never released: its watcher ends the daemon with this process */
    private TestDBus daemon;
    private DBusConnection portal;

    private DBusMessage? answer (DBusConnection connection, owned DBusMessage message, bool incoming) {
        if (!incoming || message.get_message_type () != DBusMessageType.METHOD_CALL
            || message.get_interface () != "org.freedesktop.portal.Settings") {
            return message;
        }

        DBusMessage reply = new DBusMessage.method_reply (message);
        var no_preference = new Variant.uint32 (0);
        if (message.get_member () == "ReadAll") {
            reply.set_body (new Variant.parsed ("(@a{sa{sv}} {},)"));
        } else if (message.get_body ().get_child_value (1).get_string () != "color-scheme") {
            reply = new DBusMessage.method_error_literal (message, "org.freedesktop.portal.Error.NotFound",
                                                          "no such setting");
        } else if (message.get_member () == "Read") {
            reply.set_body (new Variant.tuple ({ new Variant.variant (new Variant.variant (no_preference)) }));
        } else {
            reply.set_body (new Variant.tuple ({ new Variant.variant (no_preference) }));
        }
        try {
            connection.send_message (reply, DBusSendMessageFlags.NONE, null);
        } catch (Error e) {
            warning ("%s", e.message);
        }
        return null;
    }

    /*
     * Call before GTK starts, as GTestDBus's watcher must not inherit its drivers. False where there is no
     * dbus-daemon.
     */
    public bool up () {
        if (Environment.find_program_in_path ("dbus-daemon") == null) {
            return false;
        }

        /* GTestDBus clears the display */
        var display = Environment.get_variable ("DISPLAY");
        var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
        daemon = new TestDBus (TestDBusFlags.NONE);
        daemon.up ();
        if (display != null) {
            Environment.set_variable ("DISPLAY", display, true);
        }
        if (wayland != null) {
            Environment.set_variable ("WAYLAND_DISPLAY", wayland, true);
        }
        Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", daemon.get_bus_address (), true);

        try {
            portal = new DBusConnection.for_address_sync (
                daemon.get_bus_address (),
                DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
            portal.add_filter (answer);
            portal.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                              new Variant ("(su)", "org.freedesktop.portal.Desktop", 0), null, DBusCallFlags.NONE, -1);
        } catch (Error e) {
            error ("%s", e.message);
        }
        return true;
    }
}
