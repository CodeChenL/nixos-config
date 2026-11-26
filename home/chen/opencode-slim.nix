let
  model = id: variant: { inherit id variant; };
  k31 = model "kimi-code-plan-cn/k3.1-pro-highspeed" "max";
  # 家族首发模型（preset 按首发模型分）：
  #   opus55      = Claude Opus 5.5（变体均自适应 thinking，无独立 think 档；
  #                 走 Sub2API /v1 端点，#max → output_config.effort=max，思考深度可调）
  #   astra       = GPT-6.2 Astra xhigh      astra-fast = gpt-6.2-astra-ultrafast xhigh
  #   sol         = GPT-6.2 Sol xhigh        sol-fast   = gpt-6.2-sol-ultrafast xhigh
  #   fast 变种 = 同家族快通道（preset 名 -fast）：模型与思考档位不变，仅模型 ID 加 -ultrafast 后缀。
  claude = model "anthropic/claude-opus-5-5" "max";
  astraHead = model "openai/gpt-6.2-astra" "xhigh";
  astraFastHead = model "openai/gpt-6.2-astra-ultrafast" "xhigh";
  solHead = model "openai/gpt-6.2-sol" "xhigh";
  solFastHead = model "openai/gpt-6.2-sol-ultrafast" "xhigh";
  # 执行层（fixer/observer）跨家兜底 Sol 槽：历史 2026-11-06 曾由 6.1 降 5.6 Sol，
  # 6.2 迁移后与家族 Sol 槽合流（现同为 gpt-6.2-sol xhigh）。
  solExec = model "openai/gpt-6.2-sol" "xhigh";
  solExecFast = model "openai/gpt-6.2-sol-ultrafast" "xhigh";
  # 检索链快档。
  lunaFast = model "openai/gpt-6-luna-fast" "xhigh";
  # MiMo UltraSpeed 接回删除前的中段强兜底槽位（2026-11-26 由 v2.6-pro 换
  # ultraspeed；条目在 opencode.nix providers 手工登记，上游目录无 overlay）。
  # MiMo 当前目录不暴露变体；固定 #high 会在 fallback 重试前触发
  # VariantUnavailableError，导致切换成功后停住。使用模型默认档位。
  mimo = "xiaomi-token-plan-cn/mimo-v2.6-pro-ultraspeed";
  # 家族无关兜底（各链尾部统一，换首发不产生重复项）。
  rest = [
    mimo
    (model "deepseek/deepseek-flash" "max")
    "minimax-cn-coding-plan/MiniMax-M3.1-Flash"
  ];
  restSearch = [
    (model "deepseek/deepseek-flash" "max")
    lunaFast
    mimo
    "minimax-cn-coding-plan/MiniMax-M3.1-Flash"
  ];

  # ── 子代理模型阵容（preset）────────────────────────────────────
  # 只使用 slim 内置的 5 个角色（explorer/oracle/designer/fixer/observer），
  # 不自定义 agent——角色提示词由 slim 自动注入，配置只负责模型。
  # 按需分配：explorer 是检索岗，走检索链；oracle 是重推理岗，家族 head 首发；
  # designer/fixer/observer 要的是快与视觉（k3.1 系含图像输入），统一
  # k3.1-pro-highspeed 首发、家族 head 不进 fixer/observer。designer 的家族
  # head 上到第 2 首发位（设计判断受益强模型）；fixer/observer 第 2 位固定
  # Sol 跨家兜底（6.2 迁移后执行层与家族 Sol 槽同为 GPT-6.2 Sol；
  # kimi 失败先落 Sol，再走统一尾巴）。fast 套内所有 gpt 系
  # 模型（家族 head 与 Sol 兜底）一律走 -ultrafast 通道。opus55：fixer/
  # observer 跟随家族套的 k31→gpt 次序（Opus 首发、Sol 第 3 位），designer 的
  # Opus 占家族套的第 2 首发位（k31 首发、Sol 第 3 位）。
  # preset 与顶层 agents（skills/mcps）按字段合并，顶层不写 model 即不覆盖。
  # orchestrator 不进 preset：preset 一旦设置 orchestrator.model 就会固定
  # 主会话模型（stripOrchestratorModel 失效），其 fallback 链留在顶层 agents。
  mkFamily = head: gpt2: {
    explorer = restSearch;
    oracle = [ head k31 ] ++ rest;
    designer = [ k31 head ] ++ rest;
    fixer = [ k31 gpt2 ] ++ rest;
    observer = [ k31 gpt2 ] ++ rest;
  };
  mkFamilyAll = head: gpt2: {
    explorer = [ head ] ++ restSearch;
    oracle = [ head k31 ] ++ rest;
    designer = [ k31 head solHead ] ++ rest;
    fixer = [ head k31 gpt2 ] ++ rest;
    observer = [ head k31 gpt2 ] ++ rest;
  };
  lineups = {
    opus55 = mkFamilyAll claude solExec;
    astra = mkFamily astraHead solExec;
    astra-fast = mkFamily astraFastHead solExecFast;
    sol = mkFamily solHead solExec;
    sol-fast = mkFamily solFastHead solExecFast;
  };
  mkPreset = lineup: {
    agents = builtins.mapAttrs (_: chain: { model = chain; }) lineup;
  };
  # orchestrator 的 fallback 链（stripOrchestratorModel=true 时主模型始终由
  # /model 手选，数组只是失败切换链）：三家族 + 快速档依次兜底。
  orchestratorFallback = [ claude astraHead solHead k31 ] ++ rest;
  agentBody = {
    skills = [ "*" ];
    mcps = [ "*" ];
  };
in
{
  # $schema URL 钉 npm 最新发布版 3.0.8（unpkg 只有 npm 发布版；3.0.10 = commit
  # 39e783d 未发 npm，无对应 schema 可指）。仅作编辑器校验提示，不影响加载。
  "$schema" = "https://unpkg.com/oh-my-opencode-slim@3.0.8/oh-my-opencode-slim.schema.json";
  autoUpdate = false;
  setDefaultAgent = true;
  # Preserve the main session's selected model; keep the array as its fallback chain.
  stripOrchestratorModel = true;
  disabled_agents = [ ];
  multiplexer.type = "none";

  # 五套阵容按首发模型分；默认 = astra。按需分配：oracle 家族 head 首发，
  # designer/fixer/observer 降档 k3.1-pro-highspeed 首发（designer 第 2 位家族
  # head，fixer/observer 第 2 位 Sol 兜底），explorer 检索链首发；
  # astra-fast/sol-fast 为 -ultrafast 通道变种。切换：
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
    # 2026-11-23：slim 3.0.10 退役 continuationPolicy / initialRetryDelayMs
    # （v2 原生续跑语义接管；初试延迟不再单独可调），按上游要求移除两键。
    maxRetries = 5;
    retryDelayMs = 10000;
  };
  backgroundJobs = {
    # OpenCode 2.3 / slim 3.0.8 使用宿主原生子代理生命周期。strategy、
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
