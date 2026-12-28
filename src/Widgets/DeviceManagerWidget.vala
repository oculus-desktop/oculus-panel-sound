// -*- Mode: vala; indent-tabs-mode: nil; tab-width: 4 -*-
/*-
 * Copyright 2021 elementary, Inc. (https://elementary.io)
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Library General Public
 * License as published by the Free Software Foundation; either
 * version 2 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Library General Public License for more details.
 *
 * You should have received a copy of the GNU Library General Public
 * License along with this library; if not, write to the
 * Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
 * Boston, MA 02110-1301 USA.
 *
 * Authored by: Sean Davis <sean@bluesabre.org>
 */

public class Sound.Widgets.DeviceManagerWidget : Gtk.Box {
    public PulseAudio.Direction direction { get; set; }

    private Gtk.ListBox device_list;
    private Gtk.Revealer devices_revealer;

    private unowned PulseAudioManager pam;

    construct {
        pam = PulseAudioManager.get_default ();
        pam.new_device.connect (add_device);
        pam.notify["default-output"].connect (default_output_changed);
        pam.notify["default-input"].connect (default_input_changed);
        pam.start ();

        device_list = new Gtk.ListBox () {
            activate_on_single_click = true,
            hexpand = true,
            visible = true
        };

        var scrolled_box = new Gtk.ScrolledWindow () {
            child = device_list,
            hscrollbar_policy = Gtk.PolicyType.NEVER,
            propagate_natural_height = true,
            max_content_height = 256,
            margin_bottom = 3
        };

        devices_revealer = new Gtk.Revealer () {
            child = scrolled_box
        };

        append (devices_revealer);

        update_showable ();

        device_list.row_activated.connect ((row) => {
            var device = ((DeviceItem) row).device;
            pam.set_default_device.begin (device);
            update_preferred_devices (device);
        });
    }

    private void add_device (Device device) {
        // Avoid Built-in Analog input - output devices
        if (device.direction != direction || device.port_name == "analog-output" || device.port_name == "analog-input") {
            return;
        }

        Gtk.ListBoxRow? row = device_list.get_row_at_index (0);
        var device_item = new DeviceItem (device, row);
        device_list.append (device_item);

        // Methods, not closures: device and row would hold each other, and unplugged devices would never be freed
        device_item.activated.connect (on_item_activated);
        device.removed.connect (on_device_removed);
        device.defaulted.connect (on_device_defaulted);

        update_showable ();
    }

    private void on_item_activated (DeviceItem item) {
        pam.set_default_device.begin (item.device);
        update_preferred_devices (item.device);
    }

    private DeviceItem? item_of (Device device) {
        for (var i = 0; device_list.get_row_at_index (i) != null; i++) {
            var item = (DeviceItem) device_list.get_row_at_index (i);
            if (item.device == device) {
                return item;
            }
        }

        return null;
    }

    private void on_device_removed (Device device) {
        var item = item_of (device);
        if (item != null) {
            device.removed.disconnect (on_device_removed);
            device.defaulted.disconnect (on_device_defaulted);
            device_list.remove (item);
            update_showable ();
        }
    }

    private void on_device_defaulted (Device device) {
        var item = item_of (device);
        if (item != null) {
            item.set_default ();
            update_preferred_devices (device);
            update_showable ();
        }
    }

    /**
     * Preferred devices are stored as:
     * {
     *   device_a: last_used_unix_timestamp,
     *   device_b: last_used_unix_timestamp
     * }
     * If a device hasn't been selected in 7 days, it is removed from preferred devices.
     * Device selection happens when the user selects the device, and when the plugin
     * is initialized.
     */
    private void update_preferred_devices (Device device) {
        VariantBuilder builder = new VariantBuilder (new VariantType ("a{si}"));
        var preferred_devices = Sound.Indicator.settings.get_value ("preferred-devices");
        int32 now = (int32) (GLib.get_real_time () / 1000000);
        int32 preferred_expiry = now - (86400 * 7); // Expire unused after 7 days

        builder.add ("{si}", device.id, now);
        foreach (var dev in preferred_devices) {
            var name = dev.get_child_value (0).get_string ();
            var last_used = dev.get_child_value (1).get_int32 ();
            if (name == device.id) {
                continue;
            }
            if (last_used < preferred_expiry) {
                continue;
            }
            builder.add ("{si}", name, last_used);
        }
        Variant dictionary = builder.end ();

        device.is_priority = true;
        Sound.Indicator.settings.set_value ("preferred-devices", dictionary);
    }

    private void update_showable () {
        devices_revealer.reveal_child = device_list.get_row_at_index (1) != null;
    }

    /* There is a list for each direction, and each device is told once, by its own */
    private void default_output_changed () {
        if (direction == OUTPUT) {
            pam.default_output.defaulted ();
        }
    }

    private void default_input_changed () {
        if (direction == INPUT) {
            pam.default_input.defaulted ();
        }
    }
}
