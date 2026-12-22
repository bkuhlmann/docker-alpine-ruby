# syntax = docker/dockerfile:1.4

FROM alpine:3.25.1

LABEL description="Alchemists Alpine Ruby"
LABEL maintainer="Brooke Kuhlmann <brooke@alchemists.io>"

ARG GIT_VERSION=2.98.0
ARG RUBY_SHA=1537f7a6003c436546ecab6b48b6e7725a9af2328f45a8af7f42f41c5df90ab8
ARG RUBY_VERSION=4.0.10
ARG RUST_TOOLCHAIN_VERSION=1.100.1
ARG RUSTUP_VERISON=1.29.4

ENV LANG=C.UTF-8
ENV IRBRC=/usr/local/etc/irbrc

COPY lib/templates/gemrc.tt /usr/local/etc/gemrc
COPY lib/templates/irbrc.tt /usr/local/etc/irbrc

RUN apk add --no-cache bash

SHELL ["/bin/bash", "-o", "errexit", "-o", "nounset", "-o", "pipefail", "-c"]

RUN apk add --no-cache \
            g++ \
            gmp-dev \
            libc-dev \
            libffi-dev \
            jemalloc \
            make \
            postgresql-dev \
            postgresql-client \
            sqlite \
            tzdata \
            yaml-dev \
            yaml

# Packages
RUN <<STEPS
  apk update
  apk upgrade --available
  apk add --no-cache \
          ca-certificates \
          curl \
          gcc \
          gnupg \
          openssh \
          openssl \
          vim
  apk add --no-cache \
          --virtual .build-dependencies \
          autoconf \
          build-base \
          bzip2 \
          bzip2-dev \
          coreutils \
          curl-dev \
          dpkg-dev dpkg \
          gdbm-dev \
          glib-dev \
          libxml2-dev \
          libxslt-dev \
          linux-headers \
          ncurses-dev \
          openssl-dev \
          patch \
          procps \
          ruby \
          tcl \
          wget \
          xz \
          zlib-dev
STEPS

RUN <<STEPS
  # Rust (install)
  rustArch=
  apkArch="$(apk --print-arch)"
  case "$apkArch" in
    'x86_64')
      rustArch="x86_64-unknown-linux-musl"
      rustupUrl="https://static.rust-lang.org/rustup/archive/$RUSTUP_VERISON/x86_64-unknown-linux-musl/rustup-init"
      ;;
    'aarch64')
      rustArch="aarch64-unknown-linux-musl"
      rustupUrl="https://static.rust-lang.org/rustup/archive/$RUSTUP_VERISON/aarch64-unknown-linux-musl/rustup-init"
      ;;
  esac;

  if [ -n "$rustArch" ]; then
    mkdir -p /tmp/rust
    curl --fail --silent --show-error --location --output /tmp/rust/rustup-init "$rustupUrl"
    curl --fail \
         --silent \
         --show-error \
         --location \
         --output /tmp/rust/rustup-init.sha256 "${rustupUrl}.sha256"
    echo "$(awk '{print $1}' /tmp/rust/rustup-init.sha256) /tmp/rust/rustup-init" \
         | sha256sum --check --strict
    chmod +x /tmp/rust/rustup-init
    export RUSTUP_HOME="/tmp/rust/rustup" CARGO_HOME="/tmp/rust/cargo"
    export PATH="$CARGO_HOME/bin:$PATH"
    /tmp/rust/rustup-init -y \
                          --no-modify-path \
                          --profile minimal \
                          --default-toolchain "$RUST_TOOLCHAIN_VERSION" \
                          --default-host "$rustArch"
    rustc --version
    cargo --version
  fi;

  # Git (download)
  curl --retry 5 \
       --retry-all-errors \
       --retry-max-time 60 \
       --fail \
       --remove-on-error \
       --remote-name https://www.kernel.org/pub/software/scm/git/git-$GIT_VERSION.tar.xz
  curl --retry 5 \
       --retry-all-errors \
       --retry-max-time 60 \
       --fail \
       --remove-on-error \
       --remote-name https://www.kernel.org/pub/software/scm/git/git-$GIT_VERSION.tar.sign

  # Git (verify, uses core maintainer Junio C Hamano's signing key)
  xz --decompress git-$GIT_VERSION.tar.xz
  export GNUPGHOME
  GNUPGHOME="$(mktemp -d)"
  gpg --batch \
      --no-tty \
      --keyserver hkps://keyserver.ubuntu.com \
      --recv-keys 96E07AF25771955980DAD10020D04E5A713660A7
  gpg --batch --verify git-$GIT_VERSION.tar.sign git-$GIT_VERSION.tar
  gpgconf --kill all || true
  rm -rf "$GNUPGHOME"
  unset GNUPGHOME

  # Git (build)
  tar --extract --verbose --file git-$GIT_VERSION.tar
  (
    cd git-$GIT_VERSION || exit
    export NO_GETTEXT=1
    ./configure
    make prefix=/usr NO_GETTEXT=1 all
    make prefix=/usr NO_GETTEXT=1 INSTALL_STRIP=-s install
  )

  # Git (clean)
  rm -rf git-$GIT_VERSION
  rm -f git-$GIT_VERSION.tar
  rm -f git-$GIT_VERSION.tar.sign

  # Git (test)
  git --version
  gpg --version
  openssl version

  # Ruby (download)
  wget --quiet -O ruby.tar.xz "https://cache.ruby-lang.org/pub/ruby/${RUBY_VERSION%.*}/ruby-$RUBY_VERSION.tar.xz"
  echo "$RUBY_SHA *ruby.tar.xz" | sha256sum --check --strict
  mkdir -p /usr/src/ruby
  tar -xJf ruby.tar.xz --directory /usr/src/ruby --strip-components=1
  rm ruby.tar.xz

  # Ruby (thread patch)
  # - https://github.com/docker-library/ruby/issues/196
  # - https://bugs.ruby-lang.org/issues/14387#note-13 (patch source)
  # - https://bugs.ruby-lang.org/issues/14387#note-16 (breaks glibc which doesn't matter here)
  cd /usr/src/ruby
  wget --quiet -O "thread-stack-fix.patch" "https://bugs.ruby-lang.org/attachments/download/7081/0001-thread_pthread.c-make-get_main_stack-portable-on-lin.patch"
  echo '3ab628a51d92fdf0d2b5835e93564857aea73e0c1de00313864a94a6255cb645 *thread-stack-fix.patch' | sha256sum --check --strict
  patch -p1 -i thread-stack-fix.patch
  rm thread-stack-fix.patch

  autoconf
  gnuArch="$(dpkg-architecture --query DEB_BUILD_GNU_TYPE)"

  # Ruby (build)
  ./configure --build="$gnuArch" \
              --disable-install-doc \
              --enable-shared ${rustArch:+--enable-yjit} ${rustArch:+--enable-zjit}
  make --jobs="$(nproc)"
  make install
  rm -rf /tmp/rust
  runDeps="$( \
    scanelf --needed --nobanner --format '%n#p' --recursive /usr/local \
    | tr ',' '\n' \
    | sort -u \
    | awk 'system("[ -e /usr/local/lib/" $1 " ]") == 0 { next } { print "so:" $1 }' \
  )"
  apk add --no-network \
          --virtual .ruby-run-dependencies \
          $runDeps
  apk del --no-network .build-dependencies

  # Ruby (clean)
  cd /
  rm -r /usr/src/ruby
  ! apk --no-network list \
        --installed \
        | grep -v '^[.]ruby-run-dependencies' \
        | grep -i ruby
  [ "$(command -v ruby)" = '/usr/local/bin/ruby' ]

  # Ruby (test)
  ruby --version
  gem --version
  bundle --version
STEPS

# Configure
RUN <<STEPS
  git config set --global init.defaultBranch main
  git config set --global user.name "Test User"
  git config set --global user.email "test@example.com"

  addgroup -g 1000 app
  adduser -u 1000 -G app -D -g "" -s /bin/bash app app
STEPS

ENV EDITOR=vim
ENV GEM_HOME="/usr/local/bundle"
ENV BUNDLE_SILENCE_ROOT_WARNING=1
ENV BUNDLE_APP_CONFIG="$GEM_HOME"
ENV BUNDLE_JOBS=3
ENV BUNDLE_RETRY=3
ENV PATH="$GEM_HOME/bin:$PATH"
ENV RUBYOPT="-W:deprecated -W:performance -W:strict_unused_block --yjit --debug-frozen-string-literal"
ENV TERM=xterm
ENV LD_PRELOAD=/usr/lib/libjemalloc.so.2

RUN mkdir -p "$GEM_HOME" && chmod 1777 "$GEM_HOME"
RUN gem update --system

WORKDIR /usr/src/app
