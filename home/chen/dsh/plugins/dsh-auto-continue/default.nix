{ runCommand, fetchurl }:

# Upstream npm tarball pinned by the registry's sha512 integrity hash. The
# package ships its built host/client halves and has no runtime dependencies,
# so no pnpm/build step is required here.
runCommand "dsh-client-auto-continue-0.24.1" { } ''
  mkdir -p "$out"
  tar -xzf ${fetchurl {
    url = "https://registry.npmjs.org/dsh-client-auto-continue/-/dsh-client-auto-continue-0.24.1.tgz";
    hash = "sha512-5hLa+NkatO8Uf19sRxWXj8Aav9kn5SwzXeHwmGjN1ayMNZniaZZJv5ge0AxOXeg/DckTBRpNHOGvyP4H+SovAw==";
  }} --strip-components=1 -C "$out"
''
