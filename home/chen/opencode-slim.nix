let
  model = id: variant: { inherit id variant; };
  # 暂时注释 Kimi（k31），不再参与各角色及 orchestrator 的 fallback 链；恢复时取消注释即可。
  # k31 = model "kimi-code-plan-cn/k3.1-pro-highspeed" "max";
  # 家族首发模型（preset 按首发模型分；astra/sol 槽位保留，当前统一用 GPT-6.3 Astra）：
  #   opus55      = Claude Opus 5.5（变体均自适应 thinking，无独立 think 档；
  #                 走 Sub2API /v1 端点，#max → output_config.effort=max，思考深度可调）
  #   astra       = GPT-6.3 Astra xhigh      astra-fast = gpt-6.3-astra-fast xhigh
  #   sol         = GPT-6.3 Astra xhigh      sol-fast   = gpt-6.3-astra-fast xhigh
  #   fast 变种 = 同家族快通道（preset 名 -fast）：模型与思考档位不变，模型 ID 用 -fast 通道。
  claude = model "anthropic/claude-opus-5-5" "max";
  astraHead = model "openai/gpt-6.3-astra" "xhigh";
  astraFastHead = model "openai/gpt-6.3-astra-fast" "xhigh";
  solHead = model "openai/gpt-6.3-astra" "xhigh";
  solFastHead = model "openai/gpt-6.3-astra-fast" "xhigh";
  # 执行层（fixer/observer）跨家兜底 Sol 槽：现与家族 Sol 槽统一为 GPT-6.3 Astra
  # xhigh；保留独立槽位，以后分档时可直接改回不同模型。
  solExec = model "openai/gpt-6.3-astra" "xhigh";
  solExecFast = model "openai/gpt-6.3-astra-fast" "xhigh";
  # 检索链快档。
  lunaFast = model "openai/gpt-6-luna-fast" "xhigh";
  # MiMo 分普通/快通道（普通 preset 用 mimo-v2.6-pro，-fast preset 用
  # ultraspeed，均由 models.dev 目录提供）。MiMo 当前目录不暴露变体；固定 #high
  # 会在 fallback 重试前触发 VariantUnavailableError，导致切换成功后停住。
  mimo = "xiaomi-token-plan-cn/mimo-v2.6-pro";
  mimoFast = "xiaomi-token-plan-cn/mimo-v2.6-pro-ultraspeed";
  # 家族无关兜底（各链尾部统一，换首发不产生重复项）。普通与 fast 套在
  # MiMo 槽位分档（普通 v2.6-pro / 快通道 ultraspeed）；DeepSeek 槽统一
  # 官方 deepseek/deepseek-flash 优先于 MiniMax 的 DeepSeek-Flash。
  deepseekDirect = model "deepseek/deepseek-flash" "max";
  deepseekMinimax = model "minimax-cn-coding-plan/DeepSeek-Flash" "max";
  minimaxM4 = model "minimax-cn-coding-plan/MiniMax-M4" "max";
  deepseekOrder = [
    deepseekDirect
    deepseekMinimax
  ];
  deepseekOrderFast = deepseekOrder;
  mkRest = mimoSlot: deepseekModels: [ mimoSlot ] ++ deepseekModels ++ [ minimaxM4 ];
  mkRestSearch = mimoSlot: deepseekModels: deepseekModels ++ [ lunaFast mimoSlot minimaxM4 ];
  rest = mkRest mimo deepseekOrder;
  restSearch = mkRestSearch mimo deepseekOrder;
  restFast = mkRest mimoFast deepseekOrderFast;
  restSearchFast = mkRestSearch mimoFast deepseekOrderFast;

  # ── 子代理模型阵容（preset）────────────────────────────────────
  # 只使用 slim 内置的 5 个角色（explorer/oracle/designer/fixer/observer），
  # 不自定义 agent——角色提示词由 slim 自动注入，配置只负责模型。
  # 按需分配：explorer 是检索岗，走检索链；oracle 是重推理岗，家族 head 首发；
  # designer/fixer/observer 要的是快与视觉（k3.1 系含图像输入），统一
  # k3.1-pro-highspeed 首发、家族 head 不进 fixer/observer。designer 的家族
  # head 上到第 2 首发位（设计判断受益强模型）；fixer/observer 第 2 位固定
  # Sol 槽跨家兜底（当前 GPT-6.3 下与家族 head 统一为 GPT-6.3 Astra；保留
  # 独立 Sol/Exec 槽位以便以后分档；kimi 失败先落 GPT 槽，再走统一尾巴）。
  # fast 套内所有 gpt 系模型（家族 head 与 Sol 兜底）一律走 -fast 通道，
  # 兜底尾巴中的 MiMo 槽同时切成 ultraspeed 快通道。
  # opus55：fixer/observer 跟随家族套的 k31→gpt 次序（Opus 首发、GPT 槽第 3 位），
  # designer 的 Opus 占家族套的第 2 首发位（k31 首发、GPT 槽第 3 位）。
  # preset 与顶层 agents（skills/mcps）按字段合并，顶层不写 model 即不覆盖。3.0.11
  # 恢复了 per-agent skills/mcps 注册默认项（ADR-006），与 OpenCode 全局 permissions 并用。
  # 当前已暂时注释各链中的 k31，恢复 Kimi 时取消注释即可。
  # orchestrator 不进 preset：preset 一旦设置 orchestrator.model 就会固定
  # 主会话模型（stripOrchestratorModel 失效），其 fallback 链留在顶层 agents。
  mkFamily = head: gpt2: restTail: searchTail: {
    explorer = searchTail;
    oracle = [
      head
      # k31
    ] ++ restTail;
    designer = [
      # k31
      head
    ] ++ restTail;
    fixer = [
      # k31
      gpt2
    ] ++ restTail;
    observer = [
      # k31
      gpt2
    ] ++ restTail;
  };
  mkFamilyAll = head: gpt2: restTail: searchTail: {
    explorer = [ head ] ++ searchTail;
    oracle = [
      head
      # k31
    ] ++ restTail;
    designer = [
      # k31
      head
      solHead
    ] ++ restTail;
    fixer = [
      head
      # k31
      gpt2
    ] ++ restTail;
    observer = [
      head
      # k31
      gpt2
    ] ++ restTail;
  };
  lineups = {
    opus55 = mkFamilyAll claude solExec rest restSearch;
    astra = mkFamily astraHead solExec rest restSearch;
    astra-fast = mkFamily astraFastHead solExecFast restFast restSearchFast;
    sol = mkFamily solHead solExec rest restSearch;
    sol-fast = mkFamily solFastHead solExecFast restFast restSearchFast;
  };
  mkPreset = lineup: {
    agents = builtins.mapAttrs (_: chain: { model = chain; }) lineup;
  };
  # orchestrator 的 fallback 链（stripOrchestratorModel=true 时主模型始终由
  # /model 手选，数组只是失败切换链）：三家族 + 快速档依次兜底。
  # astraHead 与 solHead 目前同为 GPT-6.3 Astra，链里只放一次；以后分档时把 solHead 补回。
  orchestratorFallback = [
    claude
    astraHead
    # k31
  ] ++ rest;
  agentBody = {
    skills = [ "*" ];
    mcps = [ "*" ];
  };
in
{
  # $schema URL 钉 npm 最新发布版 3.0.11，仅作编辑器校验提示，不影响加载。
  "$schema" = "https://unpkg.com/oh-my-opencode-slim@3.0.11/oh-my-opencode-slim.schema.json";
  autoUpdate = false;
  setDefaultAgent = true;
  # Preserve the main session's selected model; keep the array as its fallback chain.
  stripOrchestratorModel = true;
  disabled_agents = [ ];
  multiplexer.type = "none";

  # 五套阵容按首发模型分；默认 = astra（astra/sol 当前统一用 GPT-6.3 Astra）。按需分配：oracle 家族 head 首发，
  # designer/fixer/observer 原为 k3.1-pro-highspeed 首发（当前已注释 k31，顺延至下一槽位：
  # designer 家族 head，fixer/observer Sol 兜底），explorer 检索链首发；
  # astra-fast/sol-fast 为 -fast 通道变种。切换：
  # /preset opus55|astra|astra-fast|sol|sol-fast（当前会话即时生效，只影响
  # 子代理推理设置）或 OH_MY_OPENCODE_SLIM_PRESET=<name>；改这里的 preset
  # 值则影响之后的新会话。
  preset = "astra";
  presets = {
    opus55 = mkPreset lineups.opus55;
    astra = mkPreset lineups.astra;
    astra-fast = mkPreset lineups.astra-fast;
    sol = mkPreset lineups.sol;
    sol-fast = mkPreset lineups.sol-fast;
  };

  fallback = {
    enabled = true;
    # ECONNRESET 多为网络瞬断：多试几次、退避长一些，别 0.5s 就弃主投弱
    # （2026-11-14：用户反馈"重试时间很短、老是被 fallback"）。
    # slim 3.x 退役 continuationPolicy / initialRetryDelayMs
    # （v2 原生续跑语义接管；初试延迟不再单独可调），按上游要求移除两键。
    maxRetries = 5;
    retryDelayMs = 10000;
  };
  backgroundJobs = {
    # OpenCode v2 / slim 3.x 使用宿主原生子代理生命周期。strategy、
    # maxSessionsPerAgent、stopConfirmationMs 等均属 V1 managed-only，
    # 在 V2 会拒绝加载整个插件，继而导致 orchestrator 未注册。
    mode = "native";
  };

  agents = {
    orchestrator = agentBody // {
      # 主模型由 /model 手选；此链仅作失败切换。
      model = orchestratorFallback;
    };
    explorer = agentBody;
    oracle = agentBody;
    designer = agentBody;
    fixer = agentBody;
    observer = agentBody;
  };
}
