# Stands in for gnome-settings-daemon's schema, which the build does not require
configure_file(
    input: 'media-keys.gschema.xml',
    output: 'media-keys.gschema.xml',
    copy: true,
)
stub_schemas = custom_target(
    'stub-schemas',
    output: 'gschemas.compiled',
    command: [find_program('glib-compile-schemas'), '--strict', '--targetdir=@OUTDIR@', meson.current_build_dir()],
    build_by_default: false,
)
