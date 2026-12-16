# NOTE: these MUST be provided
ARG OPERATING_SYSTEM_VERSION=*passed-in*
ARG OPERATING_SYSTEM_CODENAME=*passed-in*
ARG OPERATING_SYSTEM_ARCHITECTURE=*passed-in*
ARG INCLUDE_PASSENGER_ENTERPRISE=*passed-in*

# NOTE: these are recommended to be provided
ARG NGINX_VERSION=*passed-in*
ARG PASSENGER_VERSION=*passed-in*
ARG RELEASE_VERSION=*passed-in*
ARG OPENSSL_VERSION=*passed-in*

# NOTE: these are updated as required (build dependencies)
ARG AUTOMAKE_VERSION=1.20
ARG PCRE2_VERSION=10.50
ARG ZLIB_VERSION=1.4
ARG LIBGD_VERSION=2.3.3
ARG MODSECURITY_VERSION=3.0.18
ARG LUAJIT2_VERSION=2.1
ARG LUAJIT2_PACKAGE_VERSION=2.1-20261117
ARG LUA_RESTY_CORE_VERSION=0.1.32R1
ARG LUA_RESTY_LRUCACHE_VERSION=0.15
ARG LIBMAXMINDDB_VERSION=1.14.1

# NOTE: these are updated as required (NGINX modules)
ARG MODSECURITY_MODULE_VERSION=1.0.5
ARG HEADERS_MORE_MODULE_VERSION=0.42
ARG HTTP_AUTH_PAM_MODULE_VERSION=1.5.5
# NOTE: kept on 3.x on purpose: 4.x changes PURGE responses (JSON by default, 200 no_match instead of 404) and needs a
# full restart (new shared-memory layout); its security fixes (e.g. GHSA-rgwx-3r9w-p54r) only affect 4.x
ARG CACHE_PURGE_MODULE_VERSION=3.0.4
ARG DAV_EXT_MODULE_VERSION=3.0.0
ARG DEVEL_KIT_MODULE_VERSION=0.3.6
ARG ECHO_MODULE_VERSION=0.66
ARG FANCYINDEX_MODULE_VERSION=0.6.0
ARG NCHAN_MODULE_VERSION=1.3.9
# NOTE: LUA_MODULE_VERSION and LUA_RESTY_CORE_VERSION are a matched pair: resty-core's base.lua errors at run time unless
# ngx_lua_version is exactly the one it expects (0.1.32Rx wants 0.10.29Rx); every newer resty-core is still a release
# candidate, so bump both together once a final one ships
ARG LUA_MODULE_VERSION=0.10.29R2
ARG RTMP_MODULE_VERSION=1.2.2
ARG UPSTREAM_FAIR_MODULE_VERSION=0.1.3
ARG HTTP_GEOIP2_MODULE_VERSION=3.4
ARG NGX_MRUBY_VERSION=2.7.22
# NOTE: hiredis is cloned and built by mruby-redis (an ngx_mruby gem); MRUBY_REDIS_HIREDIS_VERSION (see build_mruby) pins
# it to this tag. hiredis >= 1.4.0's ffc.h trips mruby's -Wundef ("#if FFC_DEBUG"), but the gem builds hiredis with
# USE_WERROR=0, so that is only a warning.
ARG HIREDIS_VERSION=1.5.1

# NOTE: these are debian package versions derived from the above (for packages that will be publicly published)
# NOTE: tried using debian epoch BUT it looks like there's a bug in apt where if the package name contains a ':' character, it doesn't install the package (says nothing to be done)
# ARG DEBIAN_EPOCH_PREFIX="1:"
ARG DEBIAN_EPOCH_PREFIX=""
ARG DEBIAN_REVISION="-${RELEASE_VERSION}~${OPERATING_SYSTEM_CODENAME}1"
ARG MODSECURITY_DEB_VERSION="${DEBIAN_EPOCH_PREFIX}${MODSECURITY_VERSION}${DEBIAN_REVISION}"
ARG LUAJIT2_DEB_VERSION="${DEBIAN_EPOCH_PREFIX}${LUAJIT2_PACKAGE_VERSION}${DEBIAN_REVISION}"
ARG LUA_RESTY_CORE_DEB_VERSION="${DEBIAN_EPOCH_PREFIX}${LUA_RESTY_CORE_VERSION}${DEBIAN_REVISION}"
ARG LUA_RESTY_LRUCACHE_DEB_VERSION="${DEBIAN_EPOCH_PREFIX}${LUA_RESTY_LRUCACHE_VERSION}${DEBIAN_REVISION}"
ARG NGINX_DEB_VERSION="${DEBIAN_EPOCH_PREFIX}${NGINX_VERSION}${DEBIAN_REVISION}"
ARG PASSENGER_DEB_VERSION="${DEBIAN_EPOCH_PREFIX}${PASSENGER_VERSION}${DEBIAN_REVISION}"
ARG NGINX_PASSENGER_MODULE_DEB_VERSION="${DEBIAN_EPOCH_PREFIX}${PASSENGER_VERSION}+nginx${NGINX_VERSION}${DEBIAN_REVISION}"

######################################################################################################################################################################################################################################

FROM ubuntu:$OPERATING_SYSTEM_VERSION AS base
ARG AUTOMAKE_VERSION
WORKDIR /usr/local/build

RUN mkdir -p /usr/local/sources
RUN mkdir -p /usr/local/build
RUN mkdir -p /usr/local/deb_sources
RUN mkdir -p /usr/local/debs

# NOTE: pkg-config rather than pkgconf: on Ubuntu 20.04 pkgconf Breaks pkg-config while shipping neither
# /usr/bin/pkg-config nor pkg.m4 (both needed by the ModSecurity build); on 22.04/24.04 pkg-config provides the
# same files pkgconf would (on 24.04 it is a transitional package that installs pkgconf underneath)
RUN apt-get update &&\
    apt-get install -y software-properties-common &&\
    apt-get update &&\
    apt-get install -y apt-utils autoconf build-essential curl git libcurl4-openssl-dev libgeoip-dev liblmdb-dev libpam0g-dev libpcre2-dev libperl-dev libtool libxml2-dev libxslt-dev libyajl-dev pkg-config ruby-full ruby-dev vim wget zlib1g-dev

# NGINX seems to require a specific version of automake, but only sometimes...
RUN wget https://ftp.gnu.org/gnu/automake/automake-${AUTOMAKE_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/automake-${AUTOMAKE_VERSION}.tar.gz &&\
    cd automake-${AUTOMAKE_VERSION} &&\
    ./configure &&\
    make -j$(nproc) &&\
    make install

# NOTE: the aclocal above (prefix /usr/local) doesn't search /usr/share/aclocal, so without this, system m4 macros
# (e.g. pkg.m4) don't expand when a component regenerates its build system (e.g. ModSecurity's build.sh), which
# silently breaks its pkg-config-based library detection
ENV ACLOCAL_PATH=/usr/share/aclocal

ADD current_state.sh /usr/local/bin
ADD generate_deb.rb /usr/local/bin

# CONFIGURE REQUIREMENTS FOR MODULES
######################################################################################################################################################################################################################################

FROM base AS openssl
ARG OPENSSL_VERSION
WORKDIR /usr/local/build

RUN wget https://www.openssl.org/source/openssl-${OPENSSL_VERSION}.tar.gz -P /usr/local/sources

# Required for NGINX: https://docs.nginx.com/nginx/admin-guide/installing-nginx/installing-nginx-open-source/#compiling-and-installing-from-source
# NOTE: private prefix (not /usr): consuming stages COPY /opt/openssl in and expose it through dev symlinks in
#       /usr/local (see the nginx stage NOTE), so this build never collides with the OS openssl/libssl-dev packages
#       (libssl-dev is a hard Depends of libcurl4-openssl-dev on Ubuntu 26.04) - no deb, no purges, no snapshot needed
# NOTE: --libdir=lib because OpenSSL 3 defaults to lib64 on 64-bit Linux; install_sw skips the (slow) man pages
RUN tar -zxf /usr/local/sources/openssl-${OPENSSL_VERSION}.tar.gz &&\
    cd openssl-${OPENSSL_VERSION} &&\
    ./config --prefix=/opt/openssl --openssldir=/opt/openssl/ssl --libdir=lib shared zlib &&\
    make -j$(nproc) &&\
    make install_sw

######################################################################################################################################################################################################################################

FROM base AS pcre2
ARG PCRE2_VERSION
WORKDIR /usr/local/build

RUN current_state.sh before

# Required for NGINX: https://docs.nginx.com/nginx/admin-guide/installing-nginx/installing-nginx-open-source/#compiling-and-installing-from-source
RUN wget https://github.com/PCRE2Project/pcre2/releases/download/pcre2-${PCRE2_VERSION}/pcre2-${PCRE2_VERSION}.tar.gz -P /usr/local/sources &&\
    tar -zxf /usr/local/sources/pcre2-${PCRE2_VERSION}.tar.gz &&\
    cd pcre2-${PCRE2_VERSION} &&\
    ./configure &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb pcre2 ${PCRE2_VERSION} binary
RUN generate_deb.rb pcre2 ${PCRE2_VERSION} source

######################################################################################################################################################################################################################################

FROM base AS zlib
ARG ZLIB_VERSION
WORKDIR /usr/local/build

RUN current_state.sh before

# Required for NGINX: https://docs.nginx.com/nginx/admin-guide/installing-nginx/installing-nginx-open-source/#compiling-and-installing-from-source
RUN wget https://github.com/madler/zlib/archive/refs/tags/v${ZLIB_VERSION}.tar.gz -P /usr/local/sources &&\
    tar -zxf /usr/local/sources/v${ZLIB_VERSION}.tar.gz &&\
    cd zlib-${ZLIB_VERSION} &&\
    ./configure &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb zlib ${ZLIB_VERSION} binary
RUN generate_deb.rb zlib ${ZLIB_VERSION} source

######################################################################################################################################################################################################################################

FROM base AS libgd
ARG LIBGD_VERSION
WORKDIR /usr/local/build

RUN current_state.sh before

# Required for NGINX to run - installing latest instead of installing libgd-dev on the customer's servers
RUN wget https://github.com/libgd/libgd/releases/download/gd-${LIBGD_VERSION}/libgd-${LIBGD_VERSION}.tar.gz -P /usr/local/sources &&\
    tar -zxf /usr/local/sources/libgd-${LIBGD_VERSION}.tar.gz &&\
    cd libgd-${LIBGD_VERSION} &&\
    ./configure &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb libgd ${LIBGD_VERSION} binary

######################################################################################################################################################################################################################################

FROM base AS luajit2
ARG LUAJIT2_PACKAGE_VERSION
ARG LUAJIT2_DEB_VERSION
WORKDIR /usr/local/build

RUN current_state.sh before

# Required for the NGINX lua module
RUN wget https://github.com/openresty/luajit2/archive/refs/tags/v${LUAJIT2_PACKAGE_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/v${LUAJIT2_PACKAGE_VERSION}.tar.gz &&\
    cd luajit2-${LUAJIT2_PACKAGE_VERSION} &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb openresty-luajit ${LUAJIT2_DEB_VERSION} binary

######################################################################################################################################################################################################################################

FROM base AS lua-resty-core
ARG LUA_RESTY_CORE_VERSION
ARG LUA_RESTY_CORE_DEB_VERSION
WORKDIR /usr/local/build

RUN current_state.sh before

# Required for NGINX lua module
RUN wget https://github.com/openresty/lua-resty-core/archive/refs/tags/v${LUA_RESTY_CORE_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/v${LUA_RESTY_CORE_VERSION}.tar.gz &&\
    cd lua-resty-core-${LUA_RESTY_CORE_VERSION} &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb openresty-lua-core ${LUA_RESTY_CORE_DEB_VERSION} binary

######################################################################################################################################################################################################################################

FROM base AS lua-resty-lrucache
ARG LUA_RESTY_LRUCACHE_VERSION
ARG LUA_RESTY_LRUCACHE_DEB_VERSION
WORKDIR /usr/local/build

RUN current_state.sh before

# Required for NGINX lua module
RUN wget https://github.com/openresty/lua-resty-lrucache/archive/refs/tags/v${LUA_RESTY_LRUCACHE_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/v${LUA_RESTY_LRUCACHE_VERSION}.tar.gz &&\
    cd lua-resty-lrucache-${LUA_RESTY_LRUCACHE_VERSION} &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb openresty-lua-lrucache ${LUA_RESTY_LRUCACHE_DEB_VERSION} binary

######################################################################################################################################################################################################################################

FROM base AS libmaxminddb
ARG LIBMAXMINDDB_VERSION
WORKDIR /usr/local/build

RUN current_state.sh before

# Required for NGINX GeoIP module
RUN wget https://github.com/maxmind/libmaxminddb/releases/download/${LIBMAXMINDDB_VERSION}/libmaxminddb-${LIBMAXMINDDB_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/libmaxminddb-${LIBMAXMINDDB_VERSION}.tar.gz &&\
    cd libmaxminddb-${LIBMAXMINDDB_VERSION} &&\
    ./configure &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb libmaxminddb ${LIBMAXMINDDB_VERSION} binary

######################################################################################################################################################################################################################################

FROM base AS modsecurity
ARG MODSECURITY_VERSION
ARG MODSECURITY_DEB_VERSION
WORKDIR /usr/local/build

# Make sure we include libmaxminddb so that modsecurity compiles with GeoLite2 support
COPY --from=libmaxminddb /usr/local/debs /usr/local/debs
RUN dpkg -i /usr/local/debs/*.deb
RUN rm -rf /usr/local/debs/*.deb

# Make sure to remove any traces of old GeoIP libraries, because if both legacy GeoIP and MaxMind libraries are present, you get this bug: https://github.com/SpiderLabs/ModSecurity/issues/2041
RUN apt-get purge -y libgeoip-dev

RUN current_state.sh before

# Required for modsecurity-nginx: https://www.nginx.com/blog/compiling-and-installing-modsecurity-for-open-source-nginx/
RUN wget https://github.com/owasp-modsecurity/ModSecurity/releases/download/v${MODSECURITY_VERSION}/modsecurity-v${MODSECURITY_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/modsecurity-v${MODSECURITY_VERSION}.tar.gz &&\
    cd modsecurity-v${MODSECURITY_VERSION} &&\
    ./build.sh &&\
    ./configure --with-maxmind=/usr/local --with-pcre2 &&\
    make -j$(nproc) &&\
    make install

RUN current_state.sh after
RUN generate_deb.rb modsecurity ${MODSECURITY_DEB_VERSION} binary

######################################################################################################################################################################################################################################

FROM base AS passenger
ARG PASSENGER_VERSION
ARG NGINX_VERSION
ARG NGINX_DEB_VERSION
ARG PASSENGER_DEB_VERSION
ARG NGINX_PASSENGER_MODULE_DEB_VERSION
WORKDIR /usr/local/build

ADD setup_passenger.rb /usr/local/bin

# NOTE: prerequisites for the apache module - compilation process installs everything, unfortunately
RUN apt-get install -y apache2 apache2-dev

COPY --from=openssl /opt/openssl /opt/openssl
# NOTE: dev symlinks into /usr/local make Passenger's own build (which takes no -I/-L flags) compile/link against the
#       custom OpenSSL while still loading the OS libssl at run time (see the nginx stage NOTE for the full story)
RUN ln -s /opt/openssl/include/openssl /usr/local/include/openssl &&\
    mkdir -p /usr/local/lib/$(gcc -print-multiarch) &&\
    ln -s /opt/openssl/lib/libssl.so /opt/openssl/lib/libcrypto.so /usr/local/lib/$(gcc -print-multiarch)/

# NOTE: directory is called passenger-release-${PASSENGER_VERSION}
# NOTE: use "/usr/bin/env ruby" as shebang in Passenger executables because it's always available on C66 systems
RUN wget https://github.com/phusion/passenger/archive/refs/tags/release-${PASSENGER_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/release-${PASSENGER_VERSION}.tar.gz &&\
    cd passenger-release-${PASSENGER_VERSION} &&\
    RUBY="/usr/bin/env ruby" rake fakeroot

RUN current_state.sh before
RUN cp -a passenger-release-${PASSENGER_VERSION}/pkg/fakeroot/* /
RUN cd passenger-release-${PASSENGER_VERSION} && setup_passenger.rb
RUN current_state.sh after
RUN generate_deb.rb passenger ${PASSENGER_DEB_VERSION} binary '{"Suggests":"ruby"}'

######################################################################################################################################################################################################################################

FROM base AS passenger-enterprise-true
ARG PASSENGER_VERSION
ARG NGINX_VERSION
ARG NGINX_DEB_VERSION
ARG PASSENGER_DEB_VERSION
ARG NGINX_PASSENGER_MODULE_DEB_VERSION
WORKDIR /usr/local/build

ADD setup_passenger.rb /usr/local/bin

# NOTE: prerequisites for the apache module - compilation process installs everything, unfortunately
RUN apt-get install -y apache2 apache2-dev

COPY --from=openssl /opt/openssl /opt/openssl
# NOTE: dev symlinks into /usr/local make Passenger's own build (which takes no -I/-L flags) compile/link against the
#       custom OpenSSL while still loading the OS libssl at run time (see the nginx stage NOTE for the full story)
RUN ln -s /opt/openssl/include/openssl /usr/local/include/openssl &&\
    mkdir -p /usr/local/lib/$(gcc -print-multiarch) &&\
    ln -s /opt/openssl/lib/libssl.so /opt/openssl/lib/libcrypto.so /usr/local/lib/$(gcc -print-multiarch)/

# NOTE: check the detached signature before using the tarball. passenger_enterprise/phusion-signing-key.asc is Phusion's
#       automated software signing key (https://oss-binaries.phusionpassenger.com/auto-software-signing-gpg-key.txt). It
#       isn't committed, so the grep pins its fingerprint: a swapped key can't vouch for a swapped tarball. gpgv (always
#       present: apt depends on it) needs the key dearmored, and prints VALIDSIG only for a good signature
COPY passenger_enterprise/passenger-enterprise-server-${PASSENGER_VERSION}.tar.gz passenger_enterprise/passenger-enterprise-server-${PASSENGER_VERSION}.tar.gz.asc passenger_enterprise/phusion-signing-key.asc /usr/local/sources/
RUN gpg --dearmor < /usr/local/sources/phusion-signing-key.asc > /usr/local/sources/phusion-signing-key.gpg &&\
    gpgv --status-fd 1 --keyring /usr/local/sources/phusion-signing-key.gpg /usr/local/sources/passenger-enterprise-server-${PASSENGER_VERSION}.tar.gz.asc /usr/local/sources/passenger-enterprise-server-${PASSENGER_VERSION}.tar.gz | grep -F "[GNUPG:] VALIDSIG 16378A33A6EF16762922526E561F9B9CAC40B2F7 "

RUN tar zxf /usr/local/sources/passenger-enterprise-server-${PASSENGER_VERSION}.tar.gz &&\
    cd passenger-enterprise-server-${PASSENGER_VERSION} &&\
    RUBY="/usr/bin/env ruby" rake fakeroot

RUN current_state.sh before
RUN cp -a passenger-enterprise-server-${PASSENGER_VERSION}/pkg/fakeroot/* /
RUN cd passenger-enterprise-server-${PASSENGER_VERSION} && setup_passenger.rb
RUN current_state.sh after
RUN generate_deb.rb passenger-enterprise ${PASSENGER_DEB_VERSION} binary '{"Suggests":"ruby"}'

FROM base AS passenger-enterprise-false

FROM passenger-enterprise-${INCLUDE_PASSENGER_ENTERPRISE} AS passenger-enterprise

######################################################################################################################################################################################################################################

FROM base AS nginx

ARG NGINX_VERSION
ARG PASSENGER_VERSION
ARG RELEASE_VERSION

ARG OPENSSL_VERSION
ARG PCRE2_VERSION
ARG ZLIB_VERSION
ARG MODSECURITY_VERSION
ARG LUAJIT2_VERSION
ARG LUA_RESTY_CORE_VERSION
ARG LUA_RESTY_LRUCACHE_VERSION
ARG LIBMAXMINDDB_VERSION

ARG MODSECURITY_MODULE_VERSION
ARG HEADERS_MORE_MODULE_VERSION
ARG HTTP_AUTH_PAM_MODULE_VERSION
ARG CACHE_PURGE_MODULE_VERSION
ARG DAV_EXT_MODULE_VERSION
ARG DEVEL_KIT_MODULE_VERSION
ARG ECHO_MODULE_VERSION
ARG FANCYINDEX_MODULE_VERSION
ARG NCHAN_MODULE_VERSION
ARG LUA_MODULE_VERSION
ARG RTMP_MODULE_VERSION
ARG UPSTREAM_FAIR_MODULE_VERSION
ARG HTTP_GEOIP2_MODULE_VERSION
ARG NGX_MRUBY_VERSION
ARG HIREDIS_VERSION

ARG NGINX_DEB_VERSION

WORKDIR /usr/local/build

COPY --from=pcre2 /usr/local/debs /usr/local/debs
COPY --from=zlib /usr/local/debs /usr/local/debs
COPY --from=modsecurity /usr/local/debs /usr/local/debs
COPY --from=luajit2 /usr/local/debs /usr/local/debs
COPY --from=lua-resty-core /usr/local/debs /usr/local/debs
COPY --from=lua-resty-lrucache /usr/local/debs /usr/local/debs
COPY --from=libmaxminddb /usr/local/debs /usr/local/debs
COPY --from=libgd /usr/local/debs /usr/local/debs
RUN dpkg -i /usr/local/debs/*.deb

COPY --from=openssl /opt/openssl /opt/openssl
# NOTE: expose the custom OpenSSL via the default compiler/linker search paths: /usr/local/include precedes
#       /usr/include, and /usr/local/lib/<multiarch> is ld's first search dir, preceding /usr/lib/<multiarch> (where
#       Ubuntu 26.04's libssl-dev lives) - so NGINX's configure tests, the mruby gems, and the Passenger module builds
#       (which inherit FROM this stage) all pick it up with no flags. Deliberately NOT the CPATH/LIBRARY_PATH env vars:
#       vendored Makefiles repurpose those names (hiredis installs its libs to $(PREFIX)/$(LIBRARY_PATH), so env
#       LIBRARY_PATH breaks the mruby-redis build). Unversioned dev symlinks only and no rpath: the runtime soname
#       lookup still resolves to the OS libssl, which keeps "built with X (running with Y)" working in nginx -V
RUN ln -s /opt/openssl/include/openssl /usr/local/include/openssl &&\
    mkdir -p /usr/local/lib/$(gcc -print-multiarch) &&\
    ln -s /opt/openssl/lib/libssl.so /opt/openssl/lib/libcrypto.so /usr/local/lib/$(gcc -print-multiarch)/

ADD include_modules.rb /usr/local/bin

# MODULE SOURCES
# directory name: ModSecurity-nginx-v${MODSECURITY_MODULE_VERSION}
RUN wget https://github.com/owasp-modsecurity/ModSecurity-nginx/releases/download/v${MODSECURITY_MODULE_VERSION}/ModSecurity-nginx-v${MODSECURITY_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/ModSecurity-nginx-v${MODSECURITY_MODULE_VERSION}.tar.gz
# directory name: headers-more-nginx-module-${HEADERS_MORE_MODULE_VERSION}
RUN wget https://github.com/openresty/headers-more-nginx-module/archive/refs/tags/v${HEADERS_MORE_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${HEADERS_MORE_MODULE_VERSION}.tar.gz
# directory name: ngx_http_auth_pam_module-${HTTP_AUTH_PAM_MODULE_VERSION}
RUN wget https://github.com/sto/ngx_http_auth_pam_module/archive/refs/tags/v${HTTP_AUTH_PAM_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${HTTP_AUTH_PAM_MODULE_VERSION}.tar.gz
# NOTE: original repository is FRiCKLE/ngx_cache_purge but it doesn't have dynamic configuration and repo maintainer suggests using this fork
# https://github.com/FRiCKLE/ngx_cache_purge/issues/63
# directory name: ngx_cache_purge-${CACHE_PURGE_MODULE_VERSION}
RUN wget https://github.com/nginx-modules/ngx_cache_purge/archive/refs/tags/${CACHE_PURGE_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/${CACHE_PURGE_MODULE_VERSION}.tar.gz
# directory name: nginx-dav-ext-module-${DAV_EXT_MODULE_VERSION}
RUN wget https://github.com/arut/nginx-dav-ext-module/archive/refs/tags/v${DAV_EXT_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${DAV_EXT_MODULE_VERSION}.tar.gz
# NOTE: OpenResty's fork rather than the original vision5/ngx_devel_kit, which has stopped merging fixes: nginx 1.30.4's
#       script engine change (CVE-2026-42533 fix) needs an end opcode after each complex value, which only the fork emits
#       (v0.3.6+ detects it in the nginx headers); without it, set_by_lua arguments containing variables read a bad value
#       (https://github.com/vision5/ngx_devel_kit/issues/43)
# directory name: ngx_devel_kit-${DEVEL_KIT_MODULE_VERSION}
RUN wget https://github.com/openresty/ngx_devel_kit/archive/refs/tags/v${DEVEL_KIT_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${DEVEL_KIT_MODULE_VERSION}.tar.gz
# directory name: echo-nginx-module-${ECHO_MODULE_VERSION}
RUN wget https://github.com/openresty/echo-nginx-module/archive/refs/tags/v${ECHO_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${ECHO_MODULE_VERSION}.tar.gz
# directory name: ngx-fancyindex-${FANCYINDEX_MODULE_VERSION}
RUN wget https://github.com/aperezdc/ngx-fancyindex/releases/download/v${FANCYINDEX_MODULE_VERSION}/ngx-fancyindex-${FANCYINDEX_MODULE_VERSION}.tar.xz -P /usr/local/sources && tar xf /usr/local/sources/ngx-fancyindex-${FANCYINDEX_MODULE_VERSION}.tar.xz
# directory name: nchan-${NCHAN_MODULE_VERSION}
RUN wget https://github.com/slact/nchan/archive/refs/tags/v${NCHAN_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${NCHAN_MODULE_VERSION}.tar.gz
# directory name: lua-nginx-module-${LUA_MODULE_VERSION}
RUN wget https://github.com/openresty/lua-nginx-module/archive/refs/tags/v${LUA_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${LUA_MODULE_VERSION}.tar.gz
# directory name: nginx-rtmp-module-${RTMP_MODULE_VERSION}
RUN wget https://github.com/arut/nginx-rtmp-module/archive/refs/tags/v${RTMP_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/v${RTMP_MODULE_VERSION}.tar.gz
# directory name: nginx-upstream-fair-${UPSTREAM_FAIR_MODULE_VERSION}
RUN wget https://github.com/itoffshore/nginx-upstream-fair/archive/refs/tags/${UPSTREAM_FAIR_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/${UPSTREAM_FAIR_MODULE_VERSION}.tar.gz
# directory name: ngx_http_geoip2_module-${HTTP_GEOIP2_MODULE_VERSION}
RUN wget https://github.com/leev/ngx_http_geoip2_module/archive/refs/tags/${HTTP_GEOIP2_MODULE_VERSION}.tar.gz -P /usr/local/sources && tar zxf /usr/local/sources/${HTTP_GEOIP2_MODULE_VERSION}.tar.gz

# INSTALL NGINX

RUN current_state.sh before

ENV LUAJIT_LIB=/usr/local/lib
ENV LUAJIT_INC=/usr/local/include/luajit-${LUAJIT2_VERSION}

# NOTE: define NGINX configure options here because mruby also needs them
# NOTE: -Wno-error=discarded-qualifiers: NGINX compiles everything with -Werror; Ubuntu 26.04's glibc (2.43) makes strstr & co
#       return const char* under _GNU_SOURCE/C23, tripping old modules (nchan) that assign the result to char*
ENV NGINX_CONFIGURE_OPTIONS_WITHOUT_MODULES="\
--with-cc-opt=\"-g -O2 -fdebug-prefix-map=/usr/local/build/nginx-${NGINX_VERSION}=. -fstack-protector-strong -Wformat -Werror=format-security -fPIC -D_FORTIFY_SOURCE=2 -Wno-error=discarded-qualifiers\" \
--with-ld-opt=\"-Wl,-Bsymbolic-functions -Wl,-z,relro -Wl,-z,now -fPIC\" \
--prefix=/usr/share/nginx \
--conf-path=/etc/nginx/nginx.conf \
--http-log-path=/var/log/nginx/access.log \
--error-log-path=/var/log/nginx/error.log \
--lock-path=/var/lock/nginx.lock \
--pid-path=/run/nginx.pid \
--modules-path=/usr/lib/nginx/modules \
--http-client-body-temp-path=/var/lib/nginx/body \
--http-fastcgi-temp-path=/var/lib/nginx/fastcgi \
--http-proxy-temp-path=/var/lib/nginx/proxy \
--http-scgi-temp-path=/var/lib/nginx/scgi \
--http-uwsgi-temp-path=/var/lib/nginx/uwsgi \
--with-debug \
--with-pcre-jit \
--with-compat \
--with-ipv6 \
# NOTE: NOT adding --with-openssl flag because then the OpenSSL version is hardcoded as opposed to using what's on the server.
# With the flag not present, "nginx -V" will show both the version it was built with, and the version it's running with - for example:
# $ nginx -V 2>&1 | grep OpenSSL
# built with OpenSSL 1.1.1g  21 Apr 2020 (running with OpenSSL 1.1.1  11 Sep 2018)
# --with-openssl=/usr/local/build/openssl-${OPENSSL_VERSION} \
--with-pcre=/usr/local/build/pcre2-${PCRE2_VERSION} \
--with-zlib=/usr/local/build/zlib-${ZLIB_VERSION} \
--with-threads \
--with-mail \
--with-stream \
"

# NOTE: get NGINX source code here because mruby also needs it
RUN wget https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/nginx-${NGINX_VERSION}.tar.gz

# NOTE: NGX_MRUBY_CFLAGS: GCC >= 14 (Ubuntu 26.04 ships GCC 15) promotes these legacy-C warnings to hard errors, which
#       breaks mruby-acme-client (old CRuby openssl port); downgrade them back to warnings. Severity-only, no-op on older GCC.
RUN wget https://github.com/matsumotory/ngx_mruby/archive/refs/tags/v${NGX_MRUBY_VERSION}.tar.gz -P /usr/local/sources &&\
    tar zxf /usr/local/sources/v${NGX_MRUBY_VERSION}.tar.gz &&\
    cd ngx_mruby-${NGX_MRUBY_VERSION} &&\
    ./configure --with-ngx-src-root=/usr/local/build/nginx-${NGINX_VERSION} --with-ngx-config-opt='${NGINX_CONFIGURE_OPTIONS_WITHOUT_MODULES' &&\
    NGX_MRUBY_CFLAGS="-Wno-error=incompatible-pointer-types -Wno-error=int-conversion" MRUBY_REDIS_HIREDIS_VERSION=v${HIREDIS_VERSION} make build_mruby &&\
    make generate_gems_config

# NOTE: original --with-cc-opt had -Wdate-time, but that throws an error for the NGINX rtmp module, so removing it: https://github.com/arut/nginx-rtmp-module/issues/1235
# NOTE: couldn't think of a way to substitute NGINX_CONFIGURE_OPTIONS_WITHOUT_MODULES without echoing it to a file - everything else I tried ended up removing some characters (e.g. quotes)
RUN cd nginx-${NGINX_VERSION} &&\
    echo '#!/usr/bin/env bash' >> real_configure &&\
    echo "./configure \
        ${NGINX_CONFIGURE_OPTIONS_WITHOUT_MODULES} \
        --with-http_ssl_module \
        --with-http_stub_status_module \
        --with-http_realip_module \
        --with-http_auth_request_module \
        --with-http_v2_module \
        --with-http_dav_module \
        --with-http_slice_module \
        --with-http_addition_module \
        --with-http_flv_module \
        --with-http_geoip_module \
        --with-http_gunzip_module \
        --with-http_gzip_static_module \
        --with-http_image_filter_module \
        --with-http_mp4_module \
        --with-http_perl_module=dynamic \
        --with-http_random_index_module \
        --with-http_secure_link_module \
        --with-http_sub_module \
        --with-http_xslt_module \
        --with-mail_ssl_module \
        --with-stream_geoip_module \
        --with-stream_ssl_module \
        --with-stream_ssl_preread_module \
        --add-dynamic-module=/usr/local/build/nchan-${NCHAN_MODULE_VERSION} \
        --add-module=/usr/local/build/headers-more-nginx-module-${HEADERS_MORE_MODULE_VERSION} \
        --add-module=/usr/local/build/ngx_http_auth_pam_module-${HTTP_AUTH_PAM_MODULE_VERSION} \
        --add-module=/usr/local/build/ngx_cache_purge-${CACHE_PURGE_MODULE_VERSION} \
        --add-module=/usr/local/build/nginx-dav-ext-module-${DAV_EXT_MODULE_VERSION} \
        --add-module=/usr/local/build/ngx_devel_kit-${DEVEL_KIT_MODULE_VERSION} \
        --add-module=/usr/local/build/echo-nginx-module-${ECHO_MODULE_VERSION} \
        --add-module=/usr/local/build/ngx-fancyindex-${FANCYINDEX_MODULE_VERSION} \
        --add-module=/usr/local/build/lua-nginx-module-${LUA_MODULE_VERSION} \
        --add-module=/usr/local/build/nginx-rtmp-module-${RTMP_MODULE_VERSION} \
        --add-module=/usr/local/build/nginx-upstream-fair-${UPSTREAM_FAIR_MODULE_VERSION} \
        --add-module=/usr/local/build/ngx_http_geoip2_module-${HTTP_GEOIP2_MODULE_VERSION} \
        --add-module=/usr/local/build/ngx_mruby-${NGX_MRUBY_VERSION} \
        --add-module=/usr/local/build/ModSecurity-nginx-v${MODSECURITY_MODULE_VERSION}" >> real_configure &&\
    chmod +x ./real_configure &&\
    ./real_configure &&\
    make -j$(nproc) &&\
    make install

# make sure we have these as part of the deb
RUN mkdir -p /var/log/nginx
RUN mkdir -p /var/lib/nginx
RUN cp /usr/share/nginx/sbin/nginx /usr/sbin/nginx

# Required for NGINX to find the openresty library
RUN ln -s /usr/local/lib/lua/resty /usr/local/share/luajit-${LUAJIT2_VERSION}/resty

RUN echo "{ \
  \"NGINX_VERSION\":\"${NGINX_VERSION}\", \
  \"PASSENGER_VERSION\":\"${PASSENGER_VERSION}\", \
  \"RELEASE_VERSION\":\"${RELEASE_VERSION}\", \
  \"OPENSSL_VERSION\":\"${OPENSSL_VERSION}\", \
  \"PCRE2_VERSION\":\"${PCRE2_VERSION}\", \
  \"ZLIB_VERSION\":\"${ZLIB_VERSION}\", \
  \"MODSECURITY_VERSION\":\"${MODSECURITY_VERSION}\", \
  \"LUAJIT2_VERSION\":\"${LUAJIT2_VERSION}\", \
  \"LUA_RESTY_CORE_VERSION\":\"${LUA_RESTY_CORE_VERSION}\", \
  \"LUA_RESTY_LRUCACHE_VERSION\":\"${LUA_RESTY_LRUCACHE_VERSION}\", \
  \"LIBMAXMINDDB_VERSION\":\"${LIBMAXMINDDB_VERSION}\", \
  \"MODSECURITY_MODULE_VERSION\":\"${MODSECURITY_MODULE_VERSION}\", \
  \"HEADERS_MORE_MODULE_VERSION\":\"${HEADERS_MORE_MODULE_VERSION}\", \
  \"HTTP_AUTH_PAM_MODULE_VERSION\":\"${HTTP_AUTH_PAM_MODULE_VERSION}\", \
  \"CACHE_PURGE_MODULE_VERSION\":\"${CACHE_PURGE_MODULE_VERSION}\", \
  \"DAV_EXT_MODULE_VERSION\":\"${DAV_EXT_MODULE_VERSION}\", \
  \"DEVEL_KIT_MODULE_VERSION\":\"${DEVEL_KIT_MODULE_VERSION}\", \
  \"ECHO_MODULE_VERSION\":\"${ECHO_MODULE_VERSION}\", \
  \"FANCYINDEX_MODULE_VERSION\":\"${FANCYINDEX_MODULE_VERSION}\", \
  \"NCHAN_MODULE_VERSION\":\"${NCHAN_MODULE_VERSION}\", \
  \"LUA_MODULE_VERSION\":\"${LUA_MODULE_VERSION}\", \
  \"RTMP_MODULE_VERSION\":\"${RTMP_MODULE_VERSION}\", \
  \"UPSTREAM_FAIR_MODULE_VERSION\":\"${UPSTREAM_FAIR_MODULE_VERSION}\", \
  \"HTTP_GEOIP2_MODULE_VERSION\":\"${HTTP_GEOIP2_MODULE_VERSION}\", \
  \"NGX_MRUBY_VERSION\":\"${NGX_MRUBY_VERSION}\" \
}" >> /etc/nginx/compilation-configuration.json

RUN mkdir -p /usr/lib/nginx/modules
RUN mkdir -p /etc/nginx/modules-enabled
RUN include_modules.rb

RUN current_state.sh after
RUN rm -rf /usr/local/debs/*
# NOTE: The general approach is that if the OS offers the package, then we should use the OS package (e.g. libmaxminddb/libpcre3/libgd3),
#       and package it ourselves if it doesn't and doesn't conflict with any package (e.g. modsecurity/openresty-lua-core).
# NOTE: libpcre2-8-0 rather than libpcre3: nothing we ship links pcre1 (NGINX statically bundles pcre2, libmodsecurity
#       links libpcre2-8.so.0), and the pcre3 package was removed from Ubuntu 26.04
RUN generate_deb.rb nginx ${NGINX_DEB_VERSION} binary '{"Depends":"libcurl4-openssl-dev, libgd3, libgeoip-dev, libmaxminddb-dev, libpcre2-8-0, libxml2-dev, libxslt-dev, modsecurity, openresty-lua-core, openresty-lua-lrucache, openresty-luajit, libperl-dev, libyajl-dev"}'

######################################################################################################################################################################################################################################

FROM nginx AS nginx-passenger

ARG NGINX_DEB_VERSION
ARG PASSENGER_DEB_VERSION
ARG NGINX_PASSENGER_MODULE_DEB_VERSION

ADD include_modules.rb /usr/local/bin

RUN rm -rf /usr/local/debs/*.deb
COPY --from=passenger /usr/local/debs /usr/local/debs
RUN dpkg -i /usr/local/debs/*.deb

# make sure to clean any existing modules
RUN rm -rf /usr/lib/nginx/modules/*

RUN cd nginx-${NGINX_VERSION} &&\
    echo '#!/usr/bin/env bash' >> real_passenger_configure &&\
    echo "./configure \
        ${NGINX_CONFIGURE_OPTIONS_WITHOUT_MODULES} \
        --with-http_ssl_module \
        --with-http_stub_status_module \
        --with-http_realip_module \
        --with-http_auth_request_module \
        --with-http_v2_module \
        --with-http_dav_module \
        --with-http_slice_module \
        --with-http_addition_module \
        --with-http_flv_module \
        --with-http_geoip_module \
        --with-http_gunzip_module \
        --with-http_gzip_static_module \
        --with-http_image_filter_module \
        --with-http_mp4_module \
        --with-http_perl_module=dynamic \
        --with-http_random_index_module \
        --with-http_secure_link_module \
        --with-http_sub_module \
        --with-http_xslt_module \
        --with-mail_ssl_module \
        --with-stream_geoip_module \
        --with-stream_ssl_module \
        --with-stream_ssl_preread_module \
        --add-dynamic-module=$(passenger-config --nginx-addon-dir)" >> real_passenger_configure &&\
    chmod +x ./real_passenger_configure &&\
    ./real_passenger_configure &&\
    make -j$(nproc) modules

RUN current_state.sh before
RUN cp /usr/local/build/nginx-${NGINX_VERSION}/objs/ngx_http_passenger_module.so /usr/lib/nginx/modules/ngx_http_passenger_module.so
RUN include_modules.rb
RUN current_state.sh after
RUN generate_deb.rb nginx-module-http-passenger ${NGINX_PASSENGER_MODULE_DEB_VERSION} binary "{\"Depends\":\"passenger (= ${PASSENGER_DEB_VERSION}), nginx (= ${NGINX_DEB_VERSION})\"}"

######################################################################################################################################################################################################################################

FROM nginx AS nginx-passenger-enterprise-true

ARG NGINX_DEB_VERSION
ARG PASSENGER_DEB_VERSION
ARG NGINX_PASSENGER_MODULE_DEB_VERSION

ADD include_modules.rb /usr/local/bin

RUN rm -rf /usr/local/debs/*.deb
COPY --from=passenger-enterprise /usr/local/debs /usr/local/debs
RUN dpkg -i /usr/local/debs/*.deb

# make sure to clean any existing modules
RUN rm -rf /usr/lib/nginx/modules/*

RUN cd nginx-${NGINX_VERSION} &&\
    echo '#!/usr/bin/env bash' >> real_passenger_enterprise_configure &&\
    echo "./configure \
        ${NGINX_CONFIGURE_OPTIONS_WITHOUT_MODULES} \
        --with-http_ssl_module \
        --with-http_stub_status_module \
        --with-http_realip_module \
        --with-http_auth_request_module \
        --with-http_v2_module \
        --with-http_dav_module \
        --with-http_slice_module \
        --with-http_addition_module \
        --with-http_flv_module \
        --with-http_geoip_module \
        --with-http_gunzip_module \
        --with-http_gzip_static_module \
        --with-http_image_filter_module \
        --with-http_mp4_module \
        --with-http_perl_module=dynamic \
        --with-http_random_index_module \
        --with-http_secure_link_module \
        --with-http_sub_module \
        --with-http_xslt_module \
        --with-mail_ssl_module \
        --with-stream_geoip_module \
        --with-stream_ssl_module \
        --with-stream_ssl_preread_module \
        --add-dynamic-module=$(passenger-config --nginx-addon-dir)" >> real_passenger_enterprise_configure &&\
    chmod +x ./real_passenger_enterprise_configure &&\
    ./real_passenger_enterprise_configure &&\
    make -j$(nproc) modules

RUN current_state.sh before
RUN cp /usr/local/build/nginx-${NGINX_VERSION}/objs/ngx_http_passenger_module.so /usr/lib/nginx/modules/ngx_http_passenger_module.so
RUN include_modules.rb
RUN current_state.sh after
RUN generate_deb.rb nginx-module-http-passenger-enterprise ${NGINX_PASSENGER_MODULE_DEB_VERSION} binary "{\"Depends\":\"passenger-enterprise (= ${PASSENGER_DEB_VERSION}), nginx (= ${NGINX_DEB_VERSION})\"}"

FROM nginx AS nginx-passenger-enterprise-false

FROM nginx-passenger-enterprise-${INCLUDE_PASSENGER_ENTERPRISE} AS nginx-passenger-enterprise

######################################################################################################################################################################################################################################

FROM base AS prefinal-base

ARG OPERATING_SYSTEM_VERSION
ARG OPERATING_SYSTEM_ARCHITECTURE
ARG NGINX_VERSION
ARG PASSENGER_VERSION
ARG RELEASE_VERSION
ARG MODSECURITY_DEB_VERSION
ARG LUAJIT2_DEB_VERSION
ARG LUA_RESTY_CORE_DEB_VERSION
ARG LUA_RESTY_LRUCACHE_DEB_VERSION
ARG NGINX_DEB_VERSION
ARG PASSENGER_DEB_VERSION
ARG NGINX_PASSENGER_MODULE_DEB_VERSION

COPY --from=modsecurity /usr/local/debs /usr/local/debs
COPY --from=luajit2 /usr/local/debs /usr/local/debs
COPY --from=lua-resty-core /usr/local/debs /usr/local/debs
COPY --from=lua-resty-lrucache /usr/local/debs /usr/local/debs
COPY --from=nginx /usr/local/debs /usr/local/debs
COPY --from=nginx-passenger /usr/local/debs /usr/local/debs
COPY --from=passenger /usr/local/debs /usr/local/debs

ENV DEB_DIRECTORY="/usr/local/debs/ubuntu-${OPERATING_SYSTEM_VERSION}-${OPERATING_SYSTEM_ARCHITECTURE}-nginx-${RELEASE_VERSION}"

RUN mkdir -p ${DEB_DIRECTORY}
RUN mkdir -p ${DEB_DIRECTORY}/prerequisites
RUN mkdir -p ${DEB_DIRECTORY}/nginx

RUN mv /usr/local/debs/modsecurity_${MODSECURITY_DEB_VERSION}_*.deb \
       /usr/local/debs/openresty-luajit_${LUAJIT2_DEB_VERSION}_*.deb \
       /usr/local/debs/openresty-lua-core_${LUA_RESTY_CORE_DEB_VERSION}_*.deb \
       /usr/local/debs/openresty-lua-lrucache_${LUA_RESTY_LRUCACHE_DEB_VERSION}_*.deb \
       ${DEB_DIRECTORY}/prerequisites
RUN mv /usr/local/debs/nginx_${NGINX_DEB_VERSION}_*.deb ${DEB_DIRECTORY}/nginx

RUN mkdir -p ${DEB_DIRECTORY}/passenger
RUN mkdir -p ${DEB_DIRECTORY}/passenger-module
RUN mv /usr/local/debs/passenger_${PASSENGER_DEB_VERSION}_*.deb ${DEB_DIRECTORY}/passenger
RUN mv /usr/local/debs/nginx-module-http-passenger_${NGINX_PASSENGER_MODULE_DEB_VERSION}_*.deb ${DEB_DIRECTORY}/passenger-module

######################################################################################################################################################################################################################################

FROM prefinal-base AS prefinal-passenger-enterprise-true

COPY --from=nginx-passenger-enterprise /usr/local/debs /usr/local/debs
COPY --from=passenger-enterprise /usr/local/debs /usr/local/debs

RUN mkdir -p ${DEB_DIRECTORY}/passenger-enterprise
RUN mkdir -p ${DEB_DIRECTORY}/passenger-enterprise-module
RUN mv /usr/local/debs/passenger-enterprise_${PASSENGER_DEB_VERSION}_*.deb ${DEB_DIRECTORY}/passenger-enterprise
RUN mv /usr/local/debs/nginx-module-http-passenger-enterprise_${NGINX_PASSENGER_MODULE_DEB_VERSION}_*.deb ${DEB_DIRECTORY}/passenger-enterprise-module

FROM prefinal-base AS prefinal-passenger-enterprise-false

FROM prefinal-passenger-enterprise-${INCLUDE_PASSENGER_ENTERPRISE} AS prefinal
RUN tar -czf /nginx.tar.gz ${DEB_DIRECTORY}

######################################################################################################################################################################################################################################

FROM ubuntu:$OPERATING_SYSTEM_VERSION AS test-passenger
ARG NGINX_VERSION
ARG PASSENGER_VERSION

ENV DEBIAN_FRONTEND=noninteractive

COPY --from=prefinal /nginx.tar.gz /nginx.tar.gz

RUN tar -C / -zxvf nginx.tar.gz

# NOTE: dpkg doesn't respect dependencies if you just give it a list of all packages to install, but apt does
RUN apt update && apt install -y /usr/local/debs/**/prerequisites/*.deb /usr/local/debs/**/nginx/*.deb /usr/local/debs/**/passenger/*.deb /usr/local/debs/**/passenger-module/*.deb

# NOTE: - curl is a requirement for test_nginx.sh
#       - ruby is a requirement for Passenger
RUN apt-get update && apt-get install -y curl ruby

ADD test_nginx.sh /usr/local/bin
ADD test_nginx.conf /etc/nginx/nginx.conf
RUN test_nginx.sh
RUN touch /tmp/test_successful

######################################################################################################################################################################################################################################

FROM ubuntu:$OPERATING_SYSTEM_VERSION AS test-passenger-enterprise-true
ARG NGINX_VERSION
ARG PASSENGER_VERSION

ENV DEBIAN_FRONTEND=noninteractive

COPY --from=prefinal /nginx.tar.gz /nginx.tar.gz

RUN tar -C / -zxvf nginx.tar.gz

ADD passenger_enterprise/passenger-enterprise-license /etc/passenger-enterprise-license

# NOTE: dpkg doesn't respect dependencies if you just give it a list of all packages to install, but apt does
RUN apt update && apt install -y /usr/local/debs/**/prerequisites/*.deb /usr/local/debs/**/nginx/*.deb /usr/local/debs/**/passenger-enterprise/*.deb /usr/local/debs/**/passenger-enterprise-module/*.deb

# NOTE: - curl is a requirement for test_nginx.sh
#       - ruby is a requirement for Passenger
RUN apt-get update && apt-get install -y curl ruby

ADD test_nginx.sh /usr/local/bin
ADD test_nginx.conf /etc/nginx/nginx.conf
RUN test_nginx.sh
RUN touch /tmp/test_successful

FROM ubuntu:$OPERATING_SYSTEM_VERSION AS test-passenger-enterprise-false

FROM test-passenger-enterprise-${INCLUDE_PASSENGER_ENTERPRISE} AS test-passenger-enterprise

######################################################################################################################################################################################################################################

FROM ubuntu:$OPERATING_SYSTEM_VERSION AS final-true
COPY --from=prefinal /nginx.tar.gz /nginx.tar.gz
# NOTE: make test as dependency before this final image builds
COPY --from=test-passenger /tmp/test_successful /tmp/test_successful
COPY --from=test-passenger-enterprise /tmp/test_successful /tmp/test_successful

FROM ubuntu:$OPERATING_SYSTEM_VERSION AS final-false
COPY --from=prefinal /nginx.tar.gz /nginx.tar.gz
# NOTE: make test as dependency before this final image builds
COPY --from=test-passenger /tmp/test_successful /tmp/test_successful

FROM final-${INCLUDE_PASSENGER_ENTERPRISE} AS final
