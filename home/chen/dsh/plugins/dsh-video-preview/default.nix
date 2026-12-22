{ runCommand, fetchurl }:

# Upstream npm tarball, pinned by the registry's sha512 integrity hash. The
# package is self-contained (Host code imports only its own files and Node
# builtins; the browser half is prebuilt), so no pnpm build is needed here.
runCommand "dsh-video-preview-0.7.3" { } ''
  mkdir -p "$out"
  tar -xzf ${fetchurl {
    url = "https://registry.npmjs.org/@orderg-x/dsh-video-preview/-/dsh-video-preview-0.7.3.tgz";
    hash = "sha512-sFmP6QmzblALU5h9hKp5tYcjpJwtD649Nk8zDpuat0sOPieSdO7q+hAf49kwmu5J+JNUYc+IVWjXqShj+AGy+A==";
  }} --strip-components=1 -C "$out"
''
