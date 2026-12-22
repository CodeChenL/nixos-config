{ runCommand, fetchurl }:

# Upstream npm tarball pinned by the registry's sha512 integrity hash. The
# package ships its built host/client halves and has no runtime dependencies,
# so no pnpm/build step is required here.
runCommand "dsh-rewind-plugin-0.29.0" { } ''
  mkdir -p "$out"
  tar -xzf ${fetchurl {
    url = "https://registry.npmjs.org/dsh-rewind-plugin/-/dsh-rewind-plugin-0.29.0.tgz";
    hash = "sha512-+BPNYRyYYG1La6EIpandD2d5wtsvVhctwTa8ZcV/4U6VZ0ANmiUmljCEEp/EoMDSaoFZFdG0sLK6Sy59SxGlpQ==";
  }} --strip-components=1 -C "$out"
''
