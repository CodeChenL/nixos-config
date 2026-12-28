#!/bin/sh
set -eu

CONFIG_FILE="${1:-${CONFIG_FILE:-/etc/openclash/config.yaml}}"
[ -f "$CONFIG_FILE" ] || { echo "custom_overwrite: config not found: $CONFIG_FILE" >&2; exit 1; }
CONFIG_DIR="$(dirname "$CONFIG_FILE")"
TMP_FILE="$(mktemp "$CONFIG_DIR/.openclash_custom_overwrite.XXXXXX")"
MARKER_FILE=/tmp/o6n-openclash-overwrite.ok
rm -f "$MARKER_FILE"
MARKER_TMP_FILE="$(mktemp /tmp/.o6n-openclash-overwrite.XXXXXX)"
trap 'rm -f "$TMP_FILE" "$MARKER_TMP_FILE"' EXIT

ruby -ryaml -E UTF-8 - "$CONFIG_FILE" "$TMP_FILE" <<'RUBY'
begin
  config_file = File.expand_path(ARGV.fetch(0))
  temporary_path = ARGV.fetch(1)
  source_stat = File.stat(config_file)
  config = YAML.safe_load_file(config_file, aliases: true)
  raise 'top-level YAML value must be a mapping' unless config.is_a?(Hash)

  local_proxy_name = 'SOCKS5-Proxy'
  local_proxy = {
    'name' => local_proxy_name,
    'type' => 'socks5',
    'server' => '192.168.2.5',
    'port' => 7891,
    'udp' => true
  }
  retired_proxy_names = [
    'Aliyun-SOCKS5',
    'Aliyun-HTTPS443',
    'Aliyun-VLESS',
    'Aliyun-VLESS443'
  ]

  proxies = config['proxies'] || []
  raise 'proxies must be a sequence' unless proxies.is_a?(Array)
  proxies = proxies.reject do |proxy|
    proxy.is_a?(Hash) &&
      (proxy['name'] == local_proxy_name || retired_proxy_names.include?(proxy['name']))
  end
  config['proxies'] = [local_proxy] + proxies

  target_groups = ['手动切换', '手动选择', '自动选择', '节点选择']
  groups = config['proxy-groups']
  if !groups.nil? && !groups.is_a?(Array)
    raise 'proxy-groups must be a sequence'
  end
  (groups || []).each do |group|
    next unless group.is_a?(Hash)
    target = target_groups.any? { |name| group['name'].to_s.include?(name) }
    members = group['proxies']
    next if members.nil? && !target
    members ||= []
    raise "proxy group #{group['name'].inspect} has a non-sequence proxies value" unless members.is_a?(Array)

    members = members.reject do |name|
      retired_proxy_names.include?(name) || (target && name == local_proxy_name)
    end
    group['proxies'] = target ? [local_proxy_name] + members : members
  end

  # Only migrate references emitted by the old overwrite. Existing DIRECT and
  # other usable provider proxy settings must remain untouched.
  %w[proxy-providers rule-providers].each do |key|
    providers = config[key]
    next unless providers.is_a?(Hash)
    providers.each_value do |provider|
      next unless provider.is_a?(Hash)
      provider['proxy'] = 'DIRECT' if retired_proxy_names.include?(provider['proxy'])
    end
  end

  required_rules = [
    'DOMAIN,nenorei.cn,DIRECT',
    'DOMAIN-SUFFIX,nenorei.cn,DIRECT',
    'DOMAIN,filecdn.minimax.chat,DIRECT',
    'IP-CIDR,47.254.93.245/32,DIRECT,no-resolve'
  ]
  replaced_rules = required_rules + ['IP-CIDR,47.254.74.103/32,DIRECT,no-resolve']
  rules = config['rules'] || []
  raise 'rules must be a sequence' unless rules.is_a?(Array)
  config['rules'] = required_rules + rules.reject { |rule| replaced_rules.include?(rule) }

  rendered = config.to_yaml
  if File.binread(config_file) != rendered.b
    File.open(temporary_path, File::WRONLY | File::TRUNC, 0o600) do |temporary|
      temporary.write(rendered)
      temporary.flush
      temporary.fsync
      temporary.chmod(0o600)
      temporary.chown(source_stat.uid, source_stat.gid)
    end
    File.rename(temporary_path, config_file)
  end

  puts 'custom_overwrite: local proxy and DIRECT rules applied'
rescue StandardError => e
  warn "custom_overwrite ERROR: configuration update failed: #{e.message}"
  exit 1
end
RUBY

printf 'ok\n' > "$MARKER_TMP_FILE"
mv -f "$MARKER_TMP_FILE" "$MARKER_FILE"
