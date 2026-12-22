FROM public.ecr.aws/docker/library/ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS lexbor-build

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
        build-essential \
        ca-certificates \
        cmake \
        curl \
    && rm -rf /var/lib/apt/lists/*

COPY tests/install_lexbor.sh /tmp/install_lexbor.sh
RUN sh /tmp/install_lexbor.sh /usr/local

FROM public.ecr.aws/docker/library/ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS base

ARG DEBIAN_FRONTEND=noninteractive

COPY --from=lexbor-build /usr/local/lib/liblexbor.so* /usr/local/lib/

RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
        fonts-dejavu-core \
        fonts-noto-core \
        fonts-noto-cjk \
        fonts-urw-base35 fonts-droid-fallback \
        libgtk-3-0t64 \
        libqpdf29t64 \
        librsvg2-2 \
        libzint2.13 \
    && rm -rf /var/lib/apt/lists \
    && ldconfig \
    && useradd --create-home --uid 10001 renderer

FROM base AS toolchain

ARG DEBIAN_FRONTEND=noninteractive
ARG ZIG_VERSION=0.17.1
ARG TARGETARCH

RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
        ca-certificates \
        curl \
        libgtk-3-dev \
        libqpdf-dev \
        librsvg2-dev \
        libzint-dev \
        pkg-config \
        xz-utils \
    && rm -rf /var/lib/apt/lists

COPY --from=lexbor-build /usr/local/include/lexbor /usr/local/include/lexbor
COPY --from=lexbor-build /usr/local/lib/pkgconfig/lexbor.pc /usr/local/lib/pkgconfig/lexbor.pc

RUN case "${TARGETARCH}" in \
        amd64) zig_arch=x86_64; zig_checksum=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;; \
        arm64) zig_arch=aarch64; zig_checksum=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && curl --fail --location --silent --show-error \
        "https://ziglang.org/download/${ZIG_VERSION}/zig-${zig_arch}-linux-${ZIG_VERSION}.tar.xz" \
        --output /tmp/zig.tar.xz \
    && echo "$zig_checksum  /tmp/zig.tar.xz" | sha256sum --check --strict \
    && mkdir /opt/zig \
    && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 \
    && ln -s /opt/zig/zig /usr/local/bin/zig \
    && rm /tmp/zig.tar.xz

WORKDIR /workspace

FROM toolchain AS zhtml2pdf-build
COPY . .
RUN zig build zhtml2pdf -Doptimize=ReleaseSafe -Dcpu=baseline

FROM base AS zhtml2pdf
COPY --from=zhtml2pdf-build /workspace/zig-out/bin/zhtml2pdf /usr/local/bin/zhtml2pdf
ENV LANG=C.UTF-8
USER renderer
ENTRYPOINT ["/usr/local/bin/zhtml2pdf"]

FROM toolchain AS test-toolchain

RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
        build-essential \
        bzip2 \
        libc6-dbg \
        libgtk-3-bin \
        libwebkit2gtk-4.1-dev \
        patch \
        poppler-utils \
        python3 \
        qpdf \
    && rm -rf /var/lib/apt/lists

RUN chown renderer:renderer /workspace
COPY tests/install_valgrind.sh tests/valgrind-pidfd.patch tests/valgrind-tls-ownership.patch \
    tests/valgrind-tls-ownership.c /tmp/zhtml2pdf-valgrind/
RUN sh /tmp/zhtml2pdf-valgrind/install_valgrind.sh
USER renderer

CMD ["sh", "-c", "set -eu; broadwayd :5 > /tmp/zhtml2pdf-broadway.log 2>&1 & server=$!; trap 'kill \"$server\" 2>/dev/null || true' EXIT; sleep 1; if ! kill -0 \"$server\"; then cat /tmp/zhtml2pdf-broadway.log >&2; exit 1; fi; export GDK_BACKEND=broadway BROADWAY_DISPLAY=:5; python3 tests/reporting.py unit -- zig build test; python3 tests/test_production_quality.py; python3 tests/reporting.py integration -- timeout --kill-after=5s 15m zig build integration-test -Dwebkit-package=webkit2gtk-4.1"]

FROM test-toolchain AS test
COPY --chown=renderer:renderer . .

FROM test-toolchain AS native-diagnostic-toolchain
USER root
ARG TARGETARCH
RUN apt-get update && apt-get install --yes --no-install-recommends \
    autoconf automake clang libclang-rt-dev libexpat1-dev libtool \
    cargo-1.85 rustc-1.85 gperf meson ninja-build llvm-18 fonts-cantarell
RUN case "${TARGETARCH}" in \
        amd64) archive=http://archive.ubuntu.com/ubuntu ;; \
        arm64) archive=http://ports.ubuntu.com/ubuntu-ports ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && printf 'Types: deb-src\nURIs: %s\nSuites: noble noble-updates\nComponents: main universe\nSigned-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg\n' "$archive" \
        > /etc/apt/sources.list.d/zhtml2pdf-diagnostic.sources \
    && apt-get update \
    && cd /tmp && apt-get source fontconfig librsvg pango1.0 harfbuzz
COPY tests/glib-script-cache.patch tests/glib-source-flags.patch /tmp/
COPY tests/glib-source-flags.c /tmp/zhtml2pdf-glib-source-flags.c
RUN curl --fail --location --silent --show-error \
        https://download.gnome.org/sources/glib/2.80/glib-2.80.0.tar.xz --output /tmp/glib.tar.xz \
    && echo "8228a92f92a412160b139ae68b6345bd28f24434a7b5af150ebe21ff587a561d  /tmp/glib.tar.xz" | sha256sum --check --strict \
    && tar -xJf /tmp/glib.tar.xz -C /tmp \
    && cd /tmp/glib-2.80.0 \
    && patch -p1 < /tmp/glib-script-cache.patch \
    && patch -p1 < /tmp/glib-source-flags.patch \
    && CC=clang meson setup /tmp/glib-tsan /tmp/glib-2.80.0 \
        --prefix=/opt/native-tsan --libdir=lib --buildtype=debugoptimized \
        -Db_sanitize=thread -Db_lundef=false -Dtests=false -Dinstalled_tests=false \
        -Dintrospection=disabled -Ddocumentation=false -Dman-pages=disabled -Dselinux=disabled \
    && ninja -C /tmp/glib-tsan -j2 && ninja -C /tmp/glib-tsan install \
    && clang -fsanitize=thread /tmp/zhtml2pdf-glib-source-flags.c \
        $(PKG_CONFIG_PATH=/opt/native-tsan/lib/pkgconfig pkg-config --cflags --libs glib-2.0) \
        -Wl,-rpath,/opt/native-tsan/lib -o /tmp/zhtml2pdf-glib-source-flags \
    && TSAN_OPTIONS=external_symbolizer_path=/usr/bin/llvm-symbolizer-18 \
        /tmp/zhtml2pdf-glib-source-flags
COPY tests/fontconfig-ownership.patch /tmp/zhtml2pdf-fontconfig-ownership.patch
RUN cd /tmp/fontconfig-2.15.0 \
    && patch -p1 < /tmp/zhtml2pdf-fontconfig-ownership.patch \
    && mkdir /tmp/fontconfig-owned && cd /tmp/fontconfig-owned \
    && /tmp/fontconfig-2.15.0/configure --prefix=/usr/local \
        --sysconfdir=/etc --localstatedir=/var --disable-docs --disable-static \
    && make -j2 && make -C src install-libLTLIBRARIES && ldconfig
RUN cd /tmp/fontconfig-2.15.0 \
    && CC=clang CFLAGS="-O2 -g -fsanitize=thread" LDFLAGS="-fsanitize=thread" \
        ./configure --prefix=/opt/native-tsan --sysconfdir=/etc --localstatedir=/var --disable-docs --disable-static \
    && make -j2 && make -C src install-libLTLIBRARIES
COPY tests/diagnostic-cargo.sh /tmp/zhtml2pdf-diagnostic-cargo
COPY tests/librsvg-ownership.patch /tmp/zhtml2pdf-librsvg-ownership.patch
RUN install -m 755 /tmp/zhtml2pdf-diagnostic-cargo /usr/local/bin/zhtml2pdf-diagnostic-cargo \
    && mkdir /tmp/zhtml2pdf-cargo \
    && cd /tmp/librsvg-2.58.0+dfsg \
    && patch -p1 < /tmp/zhtml2pdf-librsvg-ownership.patch \
    && RUSTC=rustc-1.85 CARGO=/usr/local/bin/zhtml2pdf-diagnostic-cargo \
        ./configure --prefix=/usr/local --disable-pixbuf-loader --disable-introspection \
    && RUSTC=rustc-1.85 CARGO=/usr/local/bin/zhtml2pdf-diagnostic-cargo CARGO_BUILD_JOBS=2 make -j2 \
    && make install && ldconfig
COPY tests/pango-language-ownership.patch tests/pango-worker-ownership.patch tests/pango-synchronization.patch /tmp/
COPY tests/pango-worker-lifetime.c /tmp/zhtml2pdf-pango-worker-lifetime.c
RUN printf '/usr/local/lib\n' > /etc/ld.so.conf.d/00-zhtml2pdf-native.conf \
    && ldconfig \
    && cd /tmp/pango1.0-1.52.1+ds \
    && patch -p1 < /tmp/pango-language-ownership.patch \
    && patch -p1 < /tmp/pango-worker-ownership.patch \
    && patch -p1 < /tmp/pango-synchronization.patch \
    && meson setup /tmp/pango-owned . --prefix=/usr/local --libdir=lib --buildtype=debugoptimized \
        -Dintrospection=disabled -Dgtk_doc=false -Dinstall-tests=false \
    && ninja -C /tmp/pango-owned -j2 \
    && meson test -C /tmp/pango-owned --print-errorlogs testlanguage test-font test-no-fonts test-pangocairo-threads \
    && ninja -C /tmp/pango-owned install && ldconfig \
    && cc /tmp/zhtml2pdf-pango-worker-lifetime.c $(pkg-config --cflags --libs pangocairo pangoft2) \
        -Wl,-rpath,/usr/local/lib -o /tmp/zhtml2pdf-pango-worker-lifetime \
    && valgrind --error-exitcode=99 --leak-check=full \
        --show-leak-kinds=definite,indirect,possible --errors-for-leak-kinds=definite,indirect,possible \
        /tmp/zhtml2pdf-pango-worker-lifetime \
    && CC=clang PKG_CONFIG_PATH=/opt/native-tsan/lib/pkgconfig \
        meson setup /tmp/pango-tsan . --prefix=/opt/native-tsan --libdir=lib --buildtype=debugoptimized \
            -Db_sanitize=thread -Db_lundef=false \
            "-Dc_link_args=-fsanitize=thread -Wl,-rpath,/opt/native-tsan/lib" \
            -Dintrospection=disabled -Dgtk_doc=false -Dinstall-tests=false \
    && ninja -C /tmp/pango-tsan -j2 && ninja -C /tmp/pango-tsan install
RUN CC=clang CXX=clang++ PKG_CONFIG_PATH=/opt/native-tsan/lib/pkgconfig \
        meson setup /tmp/harfbuzz-tsan /tmp/harfbuzz-8.3.0 \
            --prefix=/opt/native-tsan --libdir=lib --buildtype=debugoptimized -Doptimization=1 \
            -Db_sanitize=thread -Db_lundef=false \
            "-Dc_link_args=-fsanitize=thread -Wl,-rpath,/opt/native-tsan/lib" \
            "-Dcpp_link_args=-fsanitize=thread -Wl,-rpath,/opt/native-tsan/lib" \
            -Ddocs=disabled -Dtests=disabled -Dintrospection=disabled -Dutilities=disabled \
    && ninja -C /tmp/harfbuzz-tsan -j2 && ninja -C /tmp/harfbuzz-tsan install
RUN TSAN_OPTIONS=external_symbolizer_path=/usr/bin/llvm-symbolizer-18 \
        meson test -C /tmp/pango-tsan --print-errorlogs testlanguage test-font test-no-fonts test-pangocairo-threads \
    && clang -fsanitize=thread /tmp/zhtml2pdf-pango-worker-lifetime.c \
        $(PKG_CONFIG_PATH=/opt/native-tsan/lib/pkgconfig pkg-config --cflags --libs pangocairo pangoft2) \
        -Wl,-rpath,/opt/native-tsan/lib -o /tmp/zhtml2pdf-pango-worker-lifetime-tsan \
    && TSAN_OPTIONS=external_symbolizer_path=/usr/bin/llvm-symbolizer-18 \
        /tmp/zhtml2pdf-pango-worker-lifetime-tsan
COPY tests/gtk-memory.patch /tmp/zhtml2pdf-gtk-memory.patch
COPY tests/pixman-stack.patch /tmp/zhtml2pdf-pixman-stack.patch
RUN cd /tmp && apt-get source gtk+3.0 pixman \
    && cd /tmp/gtk+3.0-* \
    && patch -p1 < /tmp/zhtml2pdf-gtk-memory.patch \
    && meson setup /tmp/gtk-memory . --prefix=/usr/local --libdir=lib --buildtype=debugoptimized \
        -Dintrospection=false -Dgtk_doc=false -Dman=false -Ddemos=false -Dexamples=false \
        -Dtests=false -Dinstalled_tests=false -Dbroadway_backend=true \
    && ninja -C /tmp/gtk-memory -j2 && ninja -C /tmp/gtk-memory install && ldconfig
RUN cd /tmp/pixman-0.42.2 \
    && patch -p1 < /tmp/zhtml2pdf-pixman-stack.patch \
    && meson setup /tmp/pixman-stack . --prefix=/usr/local --libdir=lib --buildtype=debugoptimized \
        -Dgtk=disabled -Dtests=disabled \
    && ninja -C /tmp/pixman-stack -j2 && ninja -C /tmp/pixman-stack install \
    && printf '/usr/local/lib\n' > /etc/ld.so.conf.d/00-zhtml2pdf-native.conf \
    && ldconfig
COPY tests/glvnd-ownership.patch tests/atk-bridge-memory.patch /tmp/
COPY tests/glvnd-worker-lifetime.c tests/atk-bridge-lifetime.c /tmp/
RUN cd /tmp && apt-get source libglvnd at-spi2-core \
    && cd /tmp/libglvnd-1.7.0 && patch -p1 < /tmp/glvnd-ownership.patch \
    && meson setup /tmp/glvnd-owned . --prefix=/usr/local --libdir=lib --buildtype=debugoptimized \
        --sysconfdir=/etc --datadir=/usr/share \
    && ninja -C /tmp/glvnd-owned -j2 && ninja -C /tmp/glvnd-owned install \
    && cd /tmp/at-spi2-core-2.52.0 && patch -p1 < /tmp/atk-bridge-memory.patch \
    && meson setup /tmp/atk-owned . --prefix=/usr/local --libdir=lib --buildtype=debugoptimized \
        -Dintrospection=disabled -Ddocs=false \
    && ninja -C /tmp/atk-owned -j2 && ninja -C /tmp/atk-owned install && ldconfig \
    && cc /tmp/glvnd-worker-lifetime.c -ldl -o /tmp/glvnd-worker-lifetime \
    && cc /tmp/atk-bridge-lifetime.c $(pkg-config --cflags --libs atk atk-bridge-2.0) \
        -o /tmp/atk-bridge-lifetime \
    && valgrind --error-exitcode=99 --leak-check=full \
        --show-leak-kinds=definite,indirect,possible /tmp/glvnd-worker-lifetime \
    && valgrind --error-exitcode=99 --leak-check=full \
        --show-leak-kinds=definite,indirect,possible /tmp/atk-bridge-lifetime
RUN apt-get remove --yes fonts-cantarell \
    && rm -rf /var/lib/apt/lists
USER renderer

FROM native-diagnostic-toolchain AS native-diagnostics
COPY --chown=renderer:renderer . .

FROM native-diagnostic-toolchain AS webkit-diagnostic-toolchain
USER root
RUN apt-get update \
    && apt-get build-dep --yes --no-install-recommends webkit2gtk \
    && cd /tmp && apt-get source webkit2gtk
COPY tests/webkit-print-lifetime.patch tests/webkit-string-tail.patch tests/webkit-refcount-order.patch /tmp/
RUN set -eu \
    && cd /tmp/webkit2gtk-* \
    && patch -p1 < /tmp/webkit-print-lifetime.patch \
    && patch -p1 < /tmp/webkit-string-tail.patch \
    && patch -p1 < /tmp/webkit-refcount-order.patch \
    && cmake -S . -B /tmp/webkit-tsan -G Ninja \
        -DPORT=GTK -DUSE_GTK4=OFF -DUSE_SOUP2=OFF \
        -DCMAKE_BUILD_TYPE=RelWithDebInfo \
        -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
        "-DCMAKE_C_FLAGS_RELWITHDEBINFO=-O0 -g1 -DNDEBUG -DRELEASE_WITHOUT_OPTIMIZATIONS" \
        "-DCMAKE_CXX_FLAGS_RELWITHDEBINFO=-O0 -g1 -DNDEBUG -DRELEASE_WITHOUT_OPTIMIZATIONS" \
        -DCMAKE_INSTALL_PREFIX=/opt/native-tsan \
        -DLIB_INSTALL_DIR=/opt/native-tsan/lib -DLIBEXEC_INSTALL_DIR=/opt/native-tsan/libexec \
        -DCMAKE_INSTALL_RPATH=/opt/native-tsan/lib \
        -DENABLE_SANITIZERS=thread -DUSE_SYSTEM_MALLOC=ON \
        -DENABLE_DOCUMENTATION=OFF -DENABLE_INTROSPECTION=OFF \
        -DENABLE_MINIBROWSER=OFF -DENABLE_BUBBLEWRAP_SANDBOX=ON \
        -DENABLE_GAMEPAD=OFF -DENABLE_SPEECH_SYNTHESIS=OFF \
        -DUSE_AVIF=OFF -DUSE_JPEGXL=OFF -DUSE_GSTREAMER_TRANSCODER=OFF \
        -DENABLE_WEBDRIVER=OFF -DENABLE_API_TESTS=OFF -DENABLE_TOOLS=OFF \
        -DUSE_LIBBACKTRACE=OFF \
    && cmake --build /tmp/webkit-tsan --parallel 2 \
    && cmake --install /tmp/webkit-tsan
USER renderer

FROM webkit-diagnostic-toolchain AS webkit-diagnostics
COPY --chown=renderer:renderer . .
