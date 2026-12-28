/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * Album art, read and decoded on a thread of its own at the size it is shown, and kept for the next time it is asked
 * for. Players offer pictures of any size, over files and the network.
 */
public class Sound.Services.ArtLoader {
    private const int KEPT = 16;

    private static Mutex mutex;
    private static HashTable<string, Gdk.Texture>? textures = null;
    private static Queue<string>? order = null;

    public static async Gdk.Texture load (string uri, int size, Cancellable? cancellable) throws Error {
        Gdk.Texture? texture = null;
        Error? failure = null;
        SourceFunc resume = load.callback;
        new Thread<void> ("sound-art", () => {
            try {
                texture = read (uri, size, cancellable);
            } catch (Error e) {
                failure = e;
            }

            Idle.add ((owned) resume);
        });
        yield;

        if (failure != null) {
            throw failure;
        }

        return texture;
    }

    private static Gdk.Texture read (string uri, int size, Cancellable? cancellable) throws Error {
        var file = uri.has_prefix ("file://") ? local_file (uri) : File.new_for_uri (uri);
        var key = "%d %s".printf (size, uri);
        if (file.is_native ()) {
            // Some players write the next picture over the last one
            var info = file.query_info ("time::modified,time::modified-usec,standard::size", NONE, cancellable);
            key += " %s.%u %s".printf (
                info.get_attribute_uint64 (FileAttribute.TIME_MODIFIED).to_string (),
                info.get_attribute_uint32 (FileAttribute.TIME_MODIFIED_USEC),
                info.get_size ().to_string ());
        }

        mutex.lock ();
        var kept = textures != null ? textures[key] : null;
        mutex.unlock ();
        if (kept != null) {
            return kept;
        }

        var pixbuf = new Gdk.Pixbuf.from_stream_at_scale (file.read (cancellable), size, size, true, cancellable);
        var texture = new Gdk.MemoryTexture (
            pixbuf.width, pixbuf.height,
            pixbuf.has_alpha ? Gdk.MemoryFormat.R8G8B8A8 : Gdk.MemoryFormat.R8G8B8,
            pixbuf.read_pixel_bytes (), pixbuf.rowstride);

        mutex.lock ();
        if (textures == null) {
            textures = new HashTable<string, Gdk.Texture> (str_hash, str_equal);
            order = new Queue<string> ();
        }
        if (!textures.contains (key)) {
            textures[key] = texture;
            order.push_tail (key);
            if (order.length > KEPT) {
                textures.remove (order.pop_head ());
            }
        }
        var result = textures[key];
        mutex.unlock ();

        return result;
    }

    private static File local_file (string uri) {
        var file = File.new_for_uri (uri);
        if (file.query_exists ()) {
            return file;
        }

        /* Not escaped, as a URI should be */
        var path = uri.substring ("file://".length);

        /*
         * Flatpak Chrome and Chromium give paths like "file:///tmp/.com.google.Chrome.{Hash}" while the file is in the
         * user's runtime directory, under .flatpak/com.google.Chrome. Nothing else says which app it is (their bus
         * name is "chromium"), so it is taken from the file name. Seen with Chrom(e/ium) 129.0.6668.100.
         */
        if (!FileUtils.test (path, FileTest.EXISTS)) {
            MatchInfo match;
            if (/^(\/tmp\/.)(?<appName>([a-zA-Z]*[.]){2}([a-zA-Z]*)).*$/.match (path, 0, out match)) {
                path = Path.build_path (Path.DIR_SEPARATOR_S, Environment.get_user_runtime_dir (), ".flatpak",
                                        match.fetch_named ("appName"), path);
            }
        }

        return File.new_for_path (path);
    }
}
