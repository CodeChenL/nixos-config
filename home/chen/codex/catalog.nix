# Codex model catalog generation.
#
# Three sources, merged into one catalog per provider:
#   - GPT / OpenAI models: Codex's own bundled catalog
#     (codex-rs/models-manager/models.json, read from the codex package source),
#     so their parameters are the official ones and follow the codex version —
#     this repository does not maintain a GPT model list.
#   - Non-OpenAI models (MiniMax / Xiaomi MiMo / Kimi): projected automatically
#     from the locked Models.dev v2 provider directories.  Nothing is
#     hand-listed, so vendor models appear and disappear with a Models.dev
#     update.
#   - DeepSeek: its official Codex catalog, which carries request-shape
#     metadata a generic Models.dev projection cannot infer (freeform
#     apply_patch, v2 multi-agent mode, exact reasoning levels).
#
# Output: { catalogs } — store paths keyed by catalog name.

{ inputs, lib, pkgs }:

let
  modelsDevRoot = "${inputs.models-dev}";
  readModelsDev = relativePath:
    builtins.fromTOML (builtins.readFile "${modelsDevRoot}/${relativePath}");
  canonicalModel = canonicalId: readModelsDev "models/${canonicalId}.toml";
  providerModel = providerId: modelId:
    readModelsDev "providers/${providerId}/models/${modelId}.toml";
  # Models.dev v2: a provider file either points at a canonical lab model through
  # `base_model`, or carries the full definition itself (first-party labs such as
  # MiniMax).  Provider fields win over canonical ones.
  mergedModel = providerId: modelId:
    let
      provider = providerModel providerId modelId;
    in
    if provider ? base_model
    then lib.recursiveUpdate (canonicalModel provider.base_model) provider
    else provider;

  providerModelIds = providerId:
    map (name: lib.removeSuffix ".toml" name) (lib.attrNames (lib.filterAttrs
      (name: type: type == "regular" && lib.hasSuffix ".toml" name)
      (builtins.readDir "${modelsDevRoot}/providers/${providerId}/models")));

  # Codex can only drive chat models that accept tool calls and declare a context
  # window.  Everything else in a provider directory (speech / transcription /
  # image / video, tool-less or limit-less entries) is skipped.
  isCodexModel = data:
    (data.type or "chat") == "chat"
    && lib.attrByPath [ "capabilities" "tools" "supported" ] true data
    && lib.attrByPath [ "limit" "context" ] null data != null;

  defaultBaseInstructions =
    "You are Codex, a coding agent. You and the user share the same workspace and collaborate to achieve the user's goals.";
  reasoningDescriptions = {
    none = "Disable Thinking";
    minimal = "Minimal reasoning";
    low = "Fast responses with lighter reasoning";
    medium = "Balances speed and reasoning depth for everyday tasks";
    high = "Greater reasoning depth for complex problems";
    xhigh = "Extra high reasoning depth for complex problems";
    max = "Maximum reasoning depth for the hardest problems";
    ultra = "Ultra reasoning depth";
  };

  mkModel = { slug, data, priority, baseInstructions, experimentalTools }:
    let
      modelName = data.name or slug;
      # Models.dev v2 keeps reasoning metadata under capabilities.reasoning:
      # either an explicit effort list, or a thinking toggle (mapped to the
      # closest two-state effort list — Codex has no separate toggle field).
      reasoning = lib.attrByPath [ "capabilities" "reasoning" ] { } data;
      effortLevels = lib.filter (effort: effort != "") (reasoning.effort or [ ]);
      levels =
        if effortLevels != [ ] then effortLevels
        else if reasoning.toggle or false then [ "none" "high" ]
        else [ ];
      declaredDefault = reasoning.default or { };
      declaredLevel =
        if (declaredDefault.type or "") == "effort" then declaredDefault.value or null
        else if (declaredDefault.type or "") == "toggle" then
          (if declaredDefault.value or false then "high" else "none")
        else null;
      defaultLevel =
        if declaredLevel != null && lib.elem declaredLevel levels then declaredLevel
        else if levels != [ ] then lib.last levels
        else null;
      contextWindow = data.limit.context;
      # Models.dev lists MIME types; Codex accepts only text / image / audio.
      rawModalities = lib.concatMap
        (modality:
          if modality == "text" then [ "text" ]
          else if lib.hasPrefix "image/" modality then [ "image" ]
          else if lib.hasPrefix "audio/" modality then [ "audio" ]
          else [ ])
        (lib.attrByPath [ "modalities" "input" ] [ "text" ] data);
      inputModalities = lib.unique (
        if lib.elem "text" rawModalities
        then [ "text" ] ++ lib.filter (modality: modality != "text") rawModalities
        else rawModalities
      );
    in
    {
      slug = slug;
      display_name = modelName;
      description = data.description or "${modelName} via the configured provider";
      base_instructions = baseInstructions;
      supported_reasoning_levels = map (effort: {
        inherit effort;
        description = lib.attrByPath [ effort ] "Reasoning effort: ${effort}" reasoningDescriptions;
      }) levels;
      shell_type = "shell_command";
      visibility = "list";
      supported_in_api = true;
      priority = priority;
      additional_speed_tiers = [ ];
      service_tiers = [ ];
      support_verbosity = false;
      include_skills_usage_instructions = false;
      include_plugin_usage_instructions = true;
      include_apps_usage_instructions = true;
      supports_reasoning_summary_parameter = false;
      default_reasoning_summary = "none";
      truncation_policy = {
        mode = "bytes";
        limit = 10000;
      };
      supports_image_detail_original = false;
      context_window = contextWindow;
      max_context_window = contextWindow;
      effective_context_window_percent = 95;
      experimental_supported_tools = experimentalTools;
      input_modalities = inputModalities;
      supports_search_tool = true;
      use_responses_lite = false;
      tool_mode = "code_mode_only";
    }
    // lib.optionalAttrs (defaultLevel != null) {
      default_reasoning_level = defaultLevel;
    };

  # One Models.dev provider directory → Codex entries.  Order: models still on
  # sale first, then newest release first, then slug — so both the picker order
  # and Codex's implicit default model follow Models.dev without any
  # hand-written priority.
  providerModels = source:
    let
      candidates = map
        (modelId:
          let
            data = mergedModel source.provider modelId;
          in
          {
            inherit modelId data;
            deprecated = (data.status or "") == "deprecated";
            releaseDate = data.release_date or "";
          })
        (providerModelIds source.provider);
      usable = lib.filter (candidate: isCodexModel candidate.data) candidates;
      ordered = lib.sort
        (a: b:
          if a.deprecated != b.deprecated then !a.deprecated && b.deprecated
          else if a.releaseDate != b.releaseDate then a.releaseDate > b.releaseDate
          else a.modelId < b.modelId)
        usable;
    in
    lib.imap0
      (index: candidate: mkModel {
        slug = candidate.modelId;
        data = candidate.data;
        priority = source.basePriority + index;
        baseInstructions = source.baseInstructions or defaultBaseInstructions;
        experimentalTools = source.experimentalTools or [ ];
      })
      ordered;

  # Provider directories matching the endpoints configured in config.nix.
  # basePriority only fixes the relative order between vendors; inside a
  # provider the order comes from Models.dev (see providerModels).
  providerSources = {
    kimi = {
      provider = "kimi-code-plan-cn";
      basePriority = 100;
      # The proxy route accepts exec as a function with JSON arguments.
      experimentalTools = [ "exec_function" ];
    };
    minimax = {
      provider = "minimax";
      basePriority = 200;
      baseInstructions = "You are Codex, a coding agent based on MiniMax.";
      # The provider accepts the Code Mode executor and tool discovery as functions.
      experimentalTools = [ "exec_function" ];
    };
    xiaomi = {
      provider = "xiaomi-token-plan-cn";
      basePriority = 300;
      baseInstructions = "You are MiMo, an AI assistant developed by Xiaomi.";
      # The provider accepts the Code Mode executor and tool discovery as functions.
      experimentalTools = [ "exec_function" ];
    };
  };

  # Sub2API still routes a slug that Models.dev does not list; derive it from the
  # closest generated entry so its parameters keep following Models.dev.
  proxyOnlyAliases = [
    { slug = "MiniMax-M2.1-highspeed"; from = "MiniMax-M2.1"; displayName = "MiniMax M2.1 HighSpeed"; }
  ];
  aliasModels = base:
    lib.filter (model: model != null) (map
      (alias:
        let
          source = lib.findFirst (model: model.slug == alias.from) null base;
        in
        if source == null then null
        else source // { slug = alias.slug; display_name = alias.displayName; })
      proxyOnlyAliases);

  minimaxModels = providerModels providerSources.minimax;
  xiaomiModels = providerModels providerSources.xiaomi;
  models = {
    # DeepSeek is absent on purpose: the proxy catalog replaces every
    # `deepseek-*` entry with DeepSeek's official Codex catalog below.
    proxy =
      providerModels providerSources.kimi
      ++ minimaxModels
      ++ aliasModels minimaxModels
      ++ xiaomiModels;
    xiaomi = xiaomiModels;
    minimax = minimaxModels;
  };

  # GPT / OpenAI 模型：直接用 **Codex 自带的官方目录**（codex-rs/models-manager/models.json）。
  # 参数（context_window、reasoning levels、service tiers、prefer_websockets、
  # auto_compact_token_limit、comp_hash 等）全部是官方值，随 codex 包版本自动更新，
  # 本仓库不再手写维护 GPT 列表。唯一例外是所有 GPT 模型的 context_window：对齐
  # gpt-6.1-sol 的 500k；官方 max_context_window 高于 500k 时保持原值，低于 500k
  # 时同步抬到 500k，避免默认窗口大于上限。
  codexBundledModels =
    let
      officialModels =
        (builtins.fromJSON (builtins.readFile "${pkgs.master.codex.src}/codex-rs/models-manager/models.json")).models;
      gptContextWindow = 500000;
    in
    map
      (model:
        if lib.hasPrefix "gpt-" model.slug
        then model // {
          context_window = gptContextWindow;
          max_context_window = lib.max (model.max_context_window or 0) gptContextWindow;
        }
        else model)
      officialModels;
  # Sub2API 侧仍暴露 `gpt-5.6` 这个别名（官方目录只有 gpt-5.6-sol）：从官方条目派生
  # 一条，参数随之更新，无需单独维护。
  sub2apiGptAlias =
    let
      sol = lib.findFirst (m: m.slug == "gpt-5.6-sol") null codexBundledModels;
    in
    if sol == null then [ ] else [ (sol // { slug = "gpt-5.6"; display_name = "GPT-5.6"; }) ];
  # 同一个供应商（ChenIdeaCentre 代理）下 GPT 与非 GPT 共用一个目录：官方 GPT 条目 +
  # Models.dev 投影出的非 OpenAI 条目，因此不需要切 profile / 切供应商。
  proxyCatalogBase = pkgs.writeText "codex-model-catalog-proxy-base.json"
    (builtins.toJSON { models = codexBundledModels ++ sub2apiGptAlias ++ models.proxy; });
  # DeepSeek's official Codex catalog carries request-shape metadata that
  # a generic models.dev projection cannot infer, including freeform
  # apply_patch, v2 multi-agent mode, and the exact reasoning levels.
  # Upstream setup script ships two models: deepseek-flash
  # (DeepSeek-V4.1-Flash) and deepseek-v4-pro.
  #
  # 原先是从官方 setup 脚本的 CODEX_MODELS_JSON heredoc 里抽取（fetchurl +
  # awk 标记提取）。但那个 CDN URL **没有版本号**：上游只要改一次脚本前言或
  # 注释（2026-11-27 就刷过一次）hash 就 mismatch，nixos-rebuild 直接失败。
  # 现在把抽取出的 JSON 检入仓库（内容与官方脚本内嵌的完全一致）。检入 JSON 自身的
  # sha256 = c107eb8bdd9443f4cf1383656d72795becbe83b112463ea74cb912ec9c7c614b；
  # 6093107f… 是官方 setup 脚本本体的 sha256（2026-11-27 抽取时记录，脚本无版本号会漂，
  # 不能当作 JSON 的校验值），
  # 构建期不再依赖网络、不再被上游改动打断。上游更新后重新同步：
  #   curl -fsSL https://cdn.deepseek.com/api-docs/codex-deepseek-setup-en.sh \
  #     | awk '/<<.*CODEX_MODELS_JSON/{g=1;next} g&&/^CODEX_MODELS_JSON$/{exit} g' \
  #     | jq . > home/chen/codex/deepseek-official-models.json
  # 官方目录必须仍是两个模型；上游改形状时同步 JSON 也要一并更新这里。
  # 断言挂在**会被求值**的这条绑定上：原先单独绑定的 deepseekOfficialModels 没有任何
  # 引用，let 惰性求值使断言从未执行（检入 JSON 的形状无人校验）。
  deepseekOfficialCatalog =
    let m = builtins.fromJSON (builtins.readFile ./deepseek-official-models.json);
    in assert builtins.length m.models == 2;
    pkgs.writeText "codex-deepseek-official-models.json" (builtins.toJSON {
      models = map (model: model // { supports_search_tool = true; }) m.models;
    });
  proxyCatalog = pkgs.runCommand "codex-model-catalog-proxy.json" {
    # 官方目录必须仍是两个模型（形状变了要在同步时一并更新断言）
    nativeBuildInputs = [ pkgs.jq ];
  } ''
    ${pkgs.jq}/bin/jq --slurpfile official ${deepseekOfficialCatalog} \
      '.models = ([.models[] | select((.slug | ascii_downcase | startswith("deepseek-")) | not)] + $official[0].models)' \
      ${proxyCatalogBase} > "$out"
  '';
  catalogs = {
    proxy = proxyCatalog;
    deepseek = deepseekOfficialCatalog;
    xiaomi = pkgs.writeText "codex-model-catalog-xiaomi.json" (builtins.toJSON { models = models.xiaomi; });
    minimax = pkgs.writeText "codex-model-catalog-minimax.json" (builtins.toJSON { models = models.minimax; });
  };
in
{
  inherit catalogs;
}
