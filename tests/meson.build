# Built only for `meson test`
src = meson.project_source_root() / 'src'

# The indicator's own schema, which is not installed while testing
test_schemas = custom_target(
    'test-schemas',
    input: meson.project_source_root() / 'data' / 'io.elementary.desktop.wingpanel.sound.gschema.xml',
    output: 'gschemas.compiled',
    command: [find_program('glib-compile-schemas'), '--strict', '--targetdir=@OUTDIR@',
              meson.project_source_root() / 'data'],
    build_by_default: false,
)

# Settings are kept in memory and there is no sound server to reach, so nothing here changes what you hear
test_env = environment()
test_env.set('GSETTINGS_BACKEND', 'memory')
test_env.set('GSETTINGS_SCHEMA_DIR', meson.current_build_dir())
test_env.set('PULSE_SERVER', 'unix:/nonexistent')
test_env.set('XDG_DATA_HOME', meson.current_build_dir() / 'data-home')

# Meson cannot compile two files both called Device.vala into one test
services_device = configure_file(
    input: src / 'Services' / 'Device.vala',
    output: 'ServicesDevice.vala',
    copy: true,
)

subdir('schemas')
test_env.prepend('GSETTINGS_SCHEMA_DIR', meson.current_build_dir() / 'schemas')

indicator_sources = [
    config_file,
    gresource,
    src / 'CanberraGtk4.vala',
    src / 'Device.vala',
    src / 'Indicator.vala',
    src / 'Widgets' / 'DisplayWidget.vala',
    src / 'Widgets' / 'Scale.vala',
    src / 'Widgets' / 'PlayerRow.vala',
    src / 'Widgets' / 'PlayerList.vala',
    src / 'Widgets' / 'CastRow.vala',
    src / 'Widgets' / 'DeviceManagerWidget.vala',
    src / 'Widgets' / 'DeviceItem.vala',
    src / 'Widgets' / 'Symbol.vala',
    src / 'Services' / 'PulseAudioManager.vala',
    src / 'Services' / 'MprisClient.vala',
    src / 'Services' / 'AppStreams.vala',
    src / 'Services' / 'Volume-control.vala',
    src / 'Services' / 'Manager.vala',
    services_device,
    src / 'Services' / 'MediaPlayer.vala',
    src / 'Services' / 'ShellKeyGrabber.vala',
    src / 'Services' / 'ArtLoader.vala',
    src / 'Services' / 'OsdNotification.vala',
    src / 'Services' / 'EventSounds.vala',
]

indicator_deps = [
    dependency('glib-2.0'),
    dependency('gio-2.0'),
    dependency('gobject-2.0'),
    dependency('json-glib-1.0'),
    dependency('granite-7'),
    dependency('gtk4'),
    dependency('gtk4-wayland'),
    dependency('libpulse'),
    dependency('libpulse-mainloop-glib'),
    meson.get_compiler('vala').find_library('posix'),
    dependency('libcanberra'),
    meson.get_compiler('vala').find_library('libpulse-ext', dirs: meson.project_source_root() / 'vapi'),
    meson.get_compiler('c').find_library('dl', required: false),
    wingpanel_dep,
]

test('players', executable(
        'test-players',
        'PlayersTest.vala', 'PrivateBus.vala', 'Stall.vala',
        indicator_sources,
        dependencies: indicator_deps,
        build_by_default: false,
    ),
    env: test_env,
    depends: [test_schemas, stub_schemas],
)

# The whole indicator, with fakepulse.c in place of the sound server
indicator_env = environment()
indicator_env.set('GSETTINGS_BACKEND', 'memory')
indicator_env.set('GSETTINGS_SCHEMA_DIR', meson.current_build_dir() / 'schemas', meson.current_build_dir())
indicator_env.set('XDG_DATA_HOME', meson.current_build_dir() / 'indicator-data')
indicator_env.set('CANBERRA_DRIVER', 'null')
indicator_env.set('PULSE_SERVER', 'unix:/nonexistent')

# Alone, as it owns names on the bus that the other test looks for
test('indicator', executable(
        'test-indicator',
        'IndicatorTest.vala', 'PrivateBus.vala', 'FakePulse.vala', 'fakepulse.c',
        indicator_sources,
        dependencies: indicator_deps,
        build_by_default: false,
    ),
    env: indicator_env,
    depends: [test_schemas, stub_schemas],
    is_parallel: false,
)

# What must not hold up the panel, or be done twice; each in a process of its own
stall_test = executable(
    'test-stalls',
    'StallTest.vala', 'PrivateBus.vala', 'FakePulse.vala', 'fakepulse.c', 'Stall.vala',
    indicator_sources,
    dependencies: indicator_deps,
    build_by_default: false,
)
foreach name : ['pam-once', 'stream-removal', 'defaulted-once', 'device-freed', 'streams-coalesced', 'closed-rows', 'bare-player', 'closed-twice',
                'notifications', 'grabs', 'grab-race', 'sounds']
    test('stall-' + name, stall_test,
        args: ['-p', '/stall/' + name],
        env: indicator_env,
        depends: [test_schemas, stub_schemas],
        is_parallel: false,
    )
endforeach
