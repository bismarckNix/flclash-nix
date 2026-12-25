{
  lib,
  stdenvNoCC,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  makeWrapper,
  jdk11,
  perl,
  gsettings-desktop-schemas,

  # GTK / Flutter
  gtk3,
  glib,
  pango,
  cairo,
  atk,
  gdk-pixbuf,
  fontconfig,
  freetype,
  harfbuzz,

  # Desktop integration
  libayatana-appindicator,
  libsecret,
  dbus,

  # X11 / Wayland
  libxkbcommon,
  wayland,
  libX11,
  libXcursor,
  libXi,
  libXrandr,
  libXrender,
  libXext,

  # Graphics / audio
  libGL,
  alsa-lib,
  zlib,
}:

let
  version = "0.9.7";

  runtimeLibraries = [
    stdenv.cc.cc.lib
    gsettings-desktop-schemas

    # GTK / Flutter
    gtk3
    glib
    pango
    cairo
    atk
    gdk-pixbuf
    fontconfig
    freetype
    harfbuzz

    # Desktop integration
    libayatana-appindicator
    libsecret
    dbus

    # X11 / Wayland
    libxkbcommon
    wayland
    libX11
    libXcursor
    libXi
    libXrandr
    libXrender
    libXext

    # Graphics / audio
    libGL
    alsa-lib
    zlib
  ];

  runtimeLibraryPath = lib.makeLibraryPath runtimeLibraries;
in
stdenvNoCC.mkDerivation {
  pname = "flclash";
  inherit version;

  src = fetchurl {
    url = "https://github.com/concord-net/FlClash/releases/download/v${version}/FlClash-${version}-linux-amd64.deb";
    hash = "sha256-5Kb0Dnf9TYZTyYZ1AS8ikGAuivc73g9uN1DGLedAqZk=";
  };

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    makeWrapper
    stdenv.cc
    perl
  ];

  buildInputs = runtimeLibraries;

  runtimeDependencies = [
    libayatana-appindicator
    libsecret
    libGL
  ];

  dontUnpack = true;
  dontStrip = true;
  dontAutoPatchelf = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/opt" "$out/bin" "$out/share/applications"

    dpkg-deb --extract "$src" deb

    test -d deb/opt/FlClash || {
      echo "Expected /opt/FlClash in upstream Debian package." >&2
      find deb -maxdepth 4 -type f -print >&2
      exit 1
    }

    cp -a deb/opt/FlClash "$out/opt/FlClash"

    appDir="$out/opt/FlClash"
    gui="$appDir/FlClash"
    helper="$appDir/FlClashHelperService"
    core="$appDir/FlClashCore"
    icon="$appDir/data/flutter_assets/assets/images/icon.png"

    for binary in "$gui" "$helper" "$core"; do
      if [ ! -x "$binary" ]; then
        echo "Expected executable not found: $binary" >&2
        find "$appDir" -maxdepth 3 -type f -print >&2
        exit 1
      fi
    done

    test -f "$icon" || {
      echo "FLClash icon not found: $icon" >&2
      exit 1
    }

    if [ -d "$appDir/lib" ]; then
      addAutoPatchelfSearchPath "$appDir/lib"
    fi

    # Include the JVM library required by libdartjni.so.
    addAutoPatchelfSearchPath "${jdk11.home}/lib/server"

    upstreamCoreHash="$(sha256sum "$core" | cut -d' ' -f1)"
    echo "Original Core SHA-256: $upstreamCoreHash"

    if ! autoPatchelf -- "$appDir"; then
      echo "autoPatchelf failed. Check missing dependencies above." >&2
      exit 1
    fi

    # Core's RPATH/RUNPATH changes its SHA-256. Update the embedded
    # expected hash in the helper and application manifest.
    newCoreHash="$(sha256sum "$core" | cut -d' ' -f1)"
    echo "Patched Core SHA-256: $newCoreHash"

    for file in "$helper" "$appDir/manifest.json"; do
      if ! grep -aq "$upstreamCoreHash" "$file"; then
        echo "Expected upstream Core hash not found in $file" >&2
        exit 1
      fi

      perl -0777 -pi -e \
        "s/\\Q$upstreamCoreHash\\E/$newCoreHash/g" "$file"

      if grep -aq "$upstreamCoreHash" "$file"; then
        echo "Old Core hash still present in $file" >&2
        exit 1
      fi

      if ! grep -aq "$newCoreHash" "$file"; then
        echo "Failed to update Core hash in $file" >&2
        exit 1
      fi
    done

    finalCoreHash=$(sha256sum "$core")
    echo "Final Core SHA-256: $finalCoreHash"

    echo "Final helper hash verification:"
    if grep -aqF "$newCoreHash" "$helper"; then
      echo "PASS: helper contains patched Core hash"
    else
      echo "FAIL: helper does not contain patched Core hash"
      exit 1
    fi

    echo "Final manifest hash verification:"
    if grep -aqF "$newCoreHash" "$appDir/manifest.json"; then
      echo "PASS: manifest contains patched Core hash"
    else
      echo "FAIL: manifest does not contain patched Core hash"
      exit 1
    fi

    makeWrapper "$gui" "$out/bin/flclash" \
      --prefix LD_LIBRARY_PATH : "$appDir/lib:${runtimeLibraryPath}" \
      --prefix LD_PRELOAD : "$out/lib/libflclash-skia.so" \
      --prefix XDG_DATA_DIRS : "${gsettings-desktop-schemas}/share/gsettings-schemas/${gsettings-desktop-schemas.name}"

    # Flutter compatibility shim to disable Impeller.
    mkdir -p "$out/lib"

    cat > "$TMPDIR/flclash-skia.c" <<'EOF'
    #define _GNU_SOURCE
    #include <dlfcn.h>
    #include <stdio.h>

    typedef void FlDartProject;

    FlDartProject *fl_dart_project_new(void)
    {
        typedef FlDartProject *(*new_fn)(void);
        typedef void (*set_impeller_fn)(FlDartProject *, int);

        new_fn real_new = (new_fn)dlsym(RTLD_NEXT, "fl_dart_project_new");
        set_impeller_fn set_impeller =
            (set_impeller_fn)dlsym(RTLD_NEXT, "fl_dart_project_set_enable_impeller");

        if (!real_new || !set_impeller) {
            fprintf(stderr, "[flclash-skia-shim] Failed to resolve Flutter symbols: %s\n",
                    dlerror());
            return NULL;
        }

        FlDartProject *project = real_new();

        if (project) {
            set_impeller(project, 0);
            fprintf(stderr, "[flclash-skia-shim] Impeller disabled; Skia requested.\n");
        }

        return project;
    }
    EOF

    ${stdenv.cc}/bin/cc -shared -fPIC -O2 \
      -o "$out/lib/libflclash-skia.so" \
      "$TMPDIR/flclash-skia.c" -ldl

    cat > "$out/share/applications/flclash.desktop" <<EOF
    [Desktop Entry]
    Type=Application
    Name=FLClash
    Comment=Clash Meta (Mihomo) proxy client
    Exec=$out/bin/flclash
    Icon=$icon
    Terminal=false
    Categories=Network;
    StartupNotify=true
    StartupWMClass=com.follow.clash
    MimeType=x-scheme-handler/clash;x-scheme-handler/clashmeta;x-scheme-handler/flclash;
    EOF

    runHook postInstall
  '';

  meta = {
    description = "A multi-platform proxy client based on Clash Meta (Mihomo)";
    homepage = "https://github.com/chen08209/FlClash";
    license = lib.licenses.gpl3Only;
    platforms = [ "x86_64-linux" ];
    mainProgram = "flclash";
  };
}
