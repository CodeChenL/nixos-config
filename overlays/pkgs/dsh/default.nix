# DeepSeek Harness overlay：允许 Web 服务显式监听 0.0.0.0。
#
# 上游同时拒绝 CLI 与 webserver 配置里的通配地址。这里只删掉这两处监听校验，
# 保留 API 的 Host/Origin 栅栏和启动令牌认证；需要从其他主机访问时仍须通过
# `--trusted-host` 显式列出浏览器可见的 authority。
{ upstream }:

upstream.overrideAttrs (old: {
  postInstall = (old.postInstall or "") + ''
    patch --directory="$out/lib/node_modules/@deepseek-ai/dsh" --strip=1 \
      < ${./allow-wildcard-host.patch}
  '';
})
