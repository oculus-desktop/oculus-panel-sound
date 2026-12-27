/*
 * SPDX-License-Identifier: LGPL-2.0-or-later
 * SPDX-FileCopyrightText: 2021-2024 elementary, Inc. (https://elementary.io)
 *
 * Authored by: Sean Davis <sean@bluesabre.org>
 */

public class Sound.Widgets.DeviceItem : Gtk.ListBoxRow {
    public signal void activated ();

    public Sound.Device device { get; construct; }

    private bool is_priority;
    private Gtk.CheckButton radio_button;

    public DeviceItem (Device device, Gtk.ListBoxRow? row) {
        Object (device: device);
        // Not kept: a row holding the first one would keep it after its device is unplugged
        if (row != null) {
            radio_button.set_group (((DeviceItem) row).radio_button);
        }
    }

    class construct {
        set_css_name ("modelbutton");
    }

    construct {
        var label = new Gtk.Label (device.display_name) {
            halign = START,
            hexpand = true,
            ellipsize = MIDDLE
        };

        var image = new Gtk.Image.from_icon_name (device.icon_name + "-symbolic") {
            use_fallback = true
        };

        var box = new Gtk.Box (HORIZONTAL, 6);
        box.append (label);
        box.append (image);

        radio_button = new Gtk.CheckButton () {
            child = box,
            active = device.is_default,
            hexpand = true
        };

        child = radio_button;

        selectable = false;
        visible = false;

        // A method, not a closure holding this row, which owns the button
        radio_button.toggled.connect (on_toggled);

        is_priority = device.is_priority;
        update_visible (device.is_default);
    }

    private void on_toggled () {
        if (radio_button.active) {
            activated ();
        }
        update_visible (radio_button.active);
    }

    public void set_default () {
        radio_button.active = true;
        is_priority = true;
        visible = true;
    }

    private void update_visible (bool is_default) {
        visible = is_priority || is_default;
    }
}
