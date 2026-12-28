/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * The notification showing the volume. Nothing waits for the notification server; while it has not answered, only the
 * newest values are kept, to replace the same notification once its number is known.
 */
public class Sound.Services.OsdNotification : Object {
    /* The volume could not be shown */
    public signal void failed ();

    private uint32 id = 0;
    private bool sending = false;
    private bool close_wanted = false;
    private bool forget_wanted = false;
    private string? next_icon = null;
    private int32 next_value = 0;

    public void show (string icon, int32 value) {
        next_icon = icon;
        next_value = value;
        if (!sending) {
            send.begin ();
        }
    }

    public void close () {
        next_icon = null;
        if (sending) {
            close_wanted = true;
        } else if (id != 0) {
            close_notification.begin (id);
            id = 0;
        }
    }

    /* The next one is a new notification */
    public void forget () {
        if (sending) {
            forget_wanted = true;
        } else {
            id = 0;
        }
    }

    private async Variant call (string method, Variant parameters) throws Error {
        var bus = yield Bus.get (BusType.SESSION);
        return yield bus.call ("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                               "org.freedesktop.Notifications", method, parameters, null, DBusCallFlags.NONE, 2000);
    }

    private async void send () {
        sending = true;
        while (next_icon != null) {
            var icon = next_icon;
            next_icon = null;
            /* A close asked for before this value was */
            close_wanted = false;

            var hints = new VariantBuilder (VariantType.VARDICT);
            hints.add ("{sv}", "x-canonical-private-synchronous", new Variant.string ("indicator-sound"));
            hints.add ("{sv}", "value", new Variant.int32 (next_value));
            hints.add ("{sv}", "sender-pid", new Variant.int64 (Posix.getpid ()));
            string[] actions = {};

            try {
                var reply = yield call ("Notify", new Variant (
                    "(susss^as@a{sv}i)", "wingpanel-indicator-sound", id, icon, icon, icon, actions, hints.end (), -1));
                reply.get ("(u)", out id);
            } catch (Error e) {
                warning ("Unable to show sound notification: %s", e.message);
                id = 0;
                if (!close_wanted) {
                    failed ();
                }
            }

            if (close_wanted) {
                close_wanted = false;
                if (id != 0) {
                    yield close_notification (id);
                    id = 0;
                }
            }

            if (forget_wanted) {
                forget_wanted = false;
                id = 0;
            }
        }
        sending = false;
    }

    private async void close_notification (uint32 closing) {
        try {
            yield call ("CloseNotification", new Variant ("(u)", closing));
        } catch (Error e) {
            warning ("Unable to close sound notification: %s", e.message);
        }
    }
}
