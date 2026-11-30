defmodule Wardmast.Tasks.Workspace.ConfigSchema do
  @moduledoc """
  A comprehensive, human-readable reference for every key `workspace.config`
  accepts. Served by `GET /api/workspaces/config_schema` and the MCP
  `workspace_config_schema` tool, and printed by `arb config schema`.

  Lives next to `Wardmast.Tasks.Workspace.Changes.ValidateConfig` (the enforcer
  this text documents) in core so every surface reads one copy; the enum lists
  below are literal, and `Wardmast.Tasks.Workspace.ConfigSchemaTest` asserts each
  is byte-for-byte equal to the matching `valid_*/0` function so a change to the
  validator without a matching update here fails CI instead of silently
  drifting.
  """

  @tracker_types ~w(none jira shortcut linear github gitlab)
  @merger_strategies ~w(direct gitlab github)
  @agent_types ~w(claude gemini codex grok)
  @routing_policies ~w(static by_priority by_difficulty by_budget round_robin)
  @security_modes ~w(auto strict bypass)
  @sandbox_filesystems ~w(worktree none)
  @safe_default_categories ~w(no_destructive_fs no_force_push no_secret_reads no_outside_writes no_pr_create no_async_wait no_public_upload no_gh_publish no_ci_watch)
  @review_automation_modes ~w(auto report_only propose flag notify off never disabled)
  @quota_modes ~w(throttle continue)

  # Every top-level key the reference below documents, plus the ones other
  # subsystems own (skills, refine, coordinator_notifications, the deprecated
  # security block). A `:patch_config` write of any other root is refused.
  @top_level_keys ~w(tracker merge agent review_agent security guardrails git_credentials routing review
                     review_gate notes_gate review_automation quota worker attention
                     loop standing_orders repo_paths default_repo pr_patrol review_patrol skills
                     refine coordinator_notifications review_scope)

  # Roots whose children live under `agent.security.` — writing one at the top
  # is the mistake this table exists to catch (bd-311cun).
  @security_roots ~w(sandbox permissions)

  @conductor_removed "conductor.max_concurrent was removed (bd-8qdviv): bound a machine with " <>
                       "`arb node set`, a provider with the account's `max_concurrent`, a " <>
                       "workspace's use of an account with `--share`, or a repo with " <>
                       "`worker.repos.<repo>.max_concurrent`."

  @doc "The refusal for the deleted `conductor` config key (DC1)."
  @spec conductor_removed_message() :: String.t()
  def conductor_removed_message, do: @conductor_removed

  @doc "The top-level keys a config write may set without `force`."

  @spec known_top_level_keys() :: [String.t()]
  def known_top_level_keys, do: @top_level_keys

  @doc """
  The canonical dotted path for a key written at the wrong root, or `nil` when
  there is no confident suggestion (e.g. `sandbox.backend` ->
  `agent.security.sandbox.backend`).
  """
  @spec suggest_path(String.t()) :: String.t() | nil
  def suggest_path(path) when is_binary(path) do
    case String.split(path, ".", parts: 2) do
      [root | _] when root in @security_roots -> "agent.security." <> path
      ["security" | _] -> "agent." <> path
      _ -> nil
    end
  end

  @doc false
  def tracker_types, do: @tracker_types
  @doc false
  def merger_strategies, do: @merger_strategies
  @doc false
  def agent_types, do: @agent_types
  @doc false
  def routing_policies, do: @routing_policies
  @doc false
  def security_modes, do: @security_modes
  @doc false
  def sandbox_filesystems, do: @sandbox_filesystems
  @doc false
  def safe_default_categories, do: @safe_default_categories
  @doc false
  def review_automation_modes, do: @review_automation_modes
  @doc false
  def quota_modes, do: @quota_modes

  @doc """
  The reference as a machine-readable map: the rendered `text` plus the enum
  lists it interpolates, keyed by the config field they constrain.
  """
  @spec describe() :: map()
  def describe do
    %{
      text: render(),
      enums: %{
        tracker_types: @tracker_types,
        merger_strategies: @merger_strategies,
        agent_types: @agent_types,
        routing_policies: @routing_policies,
        security_modes: @security_modes,
        sandbox_filesystems: @sandbox_filesystems,
        safe_default_categories: @safe_default_categories,
        review_automation_modes: @review_automation_modes,
        quota_modes: @quota_modes
      }
    }
  end

  @doc "Renders the full workspace config reference as plain text."
  @spec render() :: String.t()
  def render do
    """
    WORKSPACE CONFIG REFERENCE

    Every top-level key of `workspace.config` (all optional). An unknown
    top-level key is refused by `arb config set` / REST / MCP unless forced, and
    a known leaf written at the wrong root is answered with the canonical path
    (e.g. `permissions.mode` -> `agent.security.permissions.mode`). A root
    `sandbox.*` is a deprecated alias: it is written to `agent.security.sandbox.*`
    with a warning. Enforced
    server-side by Wardmast.Tasks.Workspace.Changes.ValidateConfig — this
    reference is tested against that module so it can't silently drift.

    tracker  (map)
      type    one of: #{Enum.join(@tracker_types, ", ")}     (default: none)
      config  map, adapter-specific (host/project_key/owner/repo/…);
              credentials_ref: "env:VAR" | "secret:<key>" (see `arb workspace secret`)
      claim   map, tracker metadata used when a claim creates a task:
        repo_from                 {"field": "<tracker field name>", "map": {"<value>": "<repo_paths key>"}}
                                  e.g. {"field":"Technical Area","map":{"Web app":"web","Server":"api"}}.
                                  In a multi-repo workspace a claim with no explicit repo
                                  picks it from the field (Shortcut custom field); an
                                  unmapped value falls back to default_repo, with a note.
        difficulty_from_estimate  map, estimate points (string) -> difficulty 0..5,
                                  e.g. {"1":1,"3":2,"5":3}. Seeds difficulty when none is
                                  given; unmapped/missing stays unset. Advisory: the
                                  coordinator still rates.

    merge  (map)
      strategy             one of: #{Enum.join(@merger_strategies, ", ")}   (default: direct)
      config                map, adapter-specific (owner/repo/credentials_ref/…)
      auto_merge            bool — auto-merge an approved MR/PR         (default: false)
      pr_title_format       string, e.g. "conventional_commit"
      watchdog_max_polls    positive integer, or the string "infinity"
      watch_pipeline        bool — wait for CI before declaring merged  (default: false)
      ci                    map; ci.no_rerun_jobs is a list of job-name prefixes (e.g. ["visual"])
                            that the review gate never re-runs as a flake check: a red
                            head whose failed jobs ALL match goes straight to the CI fix
                            path. A head that already failed the same job set once is
                            never re-run either, listed or not. Per-repo via merge.repos.<repo>.ci.
                            ci.triage_rerun_budget (non-negative integer, default 2; 0 = off) is how
                            many times per head the Watchdog re-runs a CI failure it triages as infra
                            or tests outside the diff before spawning a fix pass (GitHub #1144).
                            ci.max_reruns_per_sha (non-negative integer, default 2; 0 = no automatic
                            re-runs) caps ALL automatic CI re-runs of one head SHA across every site
                            (Watchdog flake/triage/cancelled/hold re-runs, the review gate's, a
                            worker's own ci_rerun). At the cap no pipeline is started: the head goes
                            to a fix pass naming the failing jobs (cancelled runs: a coordinator
                            escalation), with one ticket note. A new commit starts again (GitHub #1284).
      require_up_to_date    bool — (bd-5z9yvb) before merging an approved PR, if its head lacks
                            the target tip, Wardmast syncs the branch once (update-branch), waits
                            for CI green on the synced head, then merges. Forge-independent: it
                            covers forges that never report "behind" (GitLab merge_method=merge
                            on Free, which has no merged-results pipelines or merge trains and
                            tests the branch head alone, so this MUST stay on there). A forge
                            that already reports behind_base is handled by the existing
                            update-branch path, with no double sync. (default: true)
      sync_strategy         "merge" | "rebase" — how Wardmast brings an MR branch up to its target
                            (behind-base and the pre-merge freshness sync). GitLab only; GitHub's
                            update-branch always merges. "merge" (default) merges origin/<target>
                            into the ticket worktree and pushes a plain fast-forward, so the
                            reviewed head stays an ancestor and nothing is force-pushed; a conflict
                            goes to the conflict resolver. "rebase" uses GitLab's rebase endpoint
                            (rewrites the branch, new SHAs). GitLab projects with a fast-forward
                            or semi-linear merge method refuse merge commits and need "rebase".
                            Per repo via merge.repos.<repo>.sync_strategy. See docs/merge-sync-strategy.md
      deploy_watch          map (per repo, merge.repos.<repo>.deploy_watch) — (#967) {"job": "deploy",
                            "timeout_minutes": 90} or {"jobs": [...]}. After a merge, follow the
                            base branch pipeline and raise a coordinator alert when the deploy
                            job(s) are not success. Unset = off. See docs/deploy-watch.md
      target_red_ignore_jobs list of strings (per repo) — (bd-dtbsgx) failed jobs on the target
                            branch's pipeline that do not count as "target red" (the repo's
                            deploy_watch jobs are always ignored). target_red_stages: list of
                            stage names ignored the same way (default ["deploy", "release", "macOS smoke"];
                            GitHub's stage is the workflow name). target_red_workflows: allowlist
                            of workflow/stage names; when set, only failures there count as
                            target red (e.g. the required workflows).
      up_to_date_tolerance  non-negative integer — first-parent target commits (about one per
                            merged PR, not per commit inside it) a branch may lack and still
                            merge unsynced (default: 0 = sync for any). Trade-off: a higher
                            value avoids a sync pipeline per unrelated target commit, at the cost
                            of merging a combination CI never ran, so only raise it where main
                            runs the tests.
      max_freshness_syncs   positive integer — freshness syncs (update-branch) allowed per head
                            before the merge parks and pages (default: 3). The count restarts
                            when the head changes for any reason other than a pending sync, and
                            when a synced head reaches a merge decision (CI passed). The merge
                            queue syncs only the front PR of each target branch; the PRs
                            waiting behind it spend none until they reach the front.
      train_ci_wait_ms      positive integer, milliseconds — (bd-az0dcu) how long the auto-merge
                            lane's merge head (the one MR per target that is synced and waited on)
                            may run CI on one head SHA before the next MR takes over. Queued
                            (pending) time does not count. Default 7200000 (240 polls at the 30s
                            poll, two hours); set it to your pipeline's real run time.
      train_ci_pending_max_ms
                            positive integer, milliseconds — wall-clock cap on a merge head with no
                            running pipeline on one head SHA (queued, or none at all: the forge
                            reports "no pipeline" as pending) before the next MR takes over
                            (default: twice train_ci_wait_ms).
      train_ready_ticks     positive integer (>= 1; 0 is ignored) — polls the merge head may report
                            itself ready to merge without merging before the next MR takes over
                            (default: 10).
      train_conflict_probe  boolean — (bd-4y9dno) probe each waiting merge-train MR for a conflict
                            with its target (an in-memory `git merge-tree`, no commit, no push)
                            whenever the target moves, and resolve it while it waits (default true).
      train_ci_skip         boolean — (bd-4y9dno) push the commits of a waiting merge-train MR
                            (conflict resolutions, fix passes) with the forge's CI-skip mechanism
                            (GitLab `-o ci.skip`, GitHub `[skip ci]`), and have Wardmast trigger the
                            pipeline when the MR becomes the merge head and merge only after it is
                            green (default true; GitHub needs train_ci_workflow).
      train_ci_workflow     string — (bd-4y9dno) GitHub only: the workflow file (or id) with a
                            `workflow_dispatch` trigger that runs the PR's CI. Wardmast dispatches it
                            on the PR's head branch when a CI-skipped MR becomes the merge head.
                            Unset, GitHub pushes are never CI-skipped.
      train                 map — (bd-6dyva0) the auto-merge lane's speculative merge train.
                            depth: positive integer (default 1 = the serial train above: one MR
                            per target synced and tested at a time). With depth K > 1, up to K
                            approved, green MRs that are behind the target are tested at once on
                            stacked merge commits (target + A, target + A + B, ...) pushed to
                            Wardmast-owned refs (ref_prefix, default "arbiter/train/"), never to
                            the MR branches, and merge in order, each only when the forge's merge
                            would land exactly the tree its car tested. A red car of an MR's own
                            sends that MR back to the serial path. Per repo via
                            merge.repos.<repo>.train. Needs a forge that merges a branch that is
                            behind (GitLab merge_method merge; GitHub without "require branches to
                            be up to date"), CI that runs on the car refs (GitLab: a pipeline the
                            train creates with ARBITER_TRAIN_CAR=true, which workflow:rules must
                            admit; GitHub: on: push for the car branches, or workflow: a workflow
                            file to dispatch on them) and a repo_paths entry for the repo. While
                            worker.repos.<repo>.ci_backpressure holds, only the front car is
                            built. See docs/merge-sync-strategy.md
      repos                 map, repo_paths key -> per-repo override of any key
                            above (strategy, config, auto_merge, …). Deep-merged
                            over the workspace-level merge block, so unset
                            fields fall back field by field; e.g. a remote-less
                            repo in a github workspace:
                              arb config set merge.repos.infra.strategy direct
                            `arb server doctor` flags a forge-strategy repo with
                            no origin remote, or one whose origin is not the
                            effective merge.config owner/repo.

    agent / review_agent  (map — worker / reviewer respectively)
      type            one of: #{Enum.join(@agent_types, ", ")}, or a non-empty list of
                      those strings for a multi-provider pool           (default: claude)
      config          map, adapter-specific:
        model             concrete model name (overrides tier routing)
        credentials_ref   "env:VAR" | "secret:<key>"
        api_keys          list of credentials_refs, round-robin rotated
        tier_models       map, tier -> concrete model, e.g.
                          {"economy":"haiku","standard":"sonnet","premium":"opus"}
                          A tier may list several models, in order: the first is the
                          default, and under provider_selection most_quota or scored
                          the router may spend any listed model (each on its own
                          quota pool), e.g. agy: {"economy":["gemini-3.8-flash-low",
                          "claude-sonnet-4-6"]}
        thinking_argv     map, thinking level -> extra CLI argv, e.g.
                          {"high":["--effort","high"]}
        <provider>        (claude|gemini|codex) map — per-provider override
                          scope. In a multi-provider pool the flat keys above
                          are SHARED by every provider; nest an override here
                          to scope it to one adapter, e.g.
                          agent.config.codex.tier_models. A provider's own
                          sub-map is merged over the flat keys for that
                          provider only, so it never leaks to another.
      security        map — see "security" below; layered under agent.security
                      (workspace-level override of the install-wide default)
      cross_family    (review_agent only) bool — the ReviewGate reviewer's model
                      family must differ from the implementer's (bd-a1ke2c).
                      Every review pass (rounds, re-reviews, print-timeout
                      rotation) uses one family per task, picked by most quota
                      left among review_agent.type's other families at that
                      family's reviewer tier (Wardmast.Agents.ModelFamily). A
                      same-family review only when every other family is
                      unconfigured, quota-held, auth-expired or circuit-broken
                      — immediately, and recorded on the round. (default: false)

    security  (map, nested at agent.security)
      CANONICAL PATH: agent.security.permissions.mode
      ALWAYS WRITE THE FULL PATH: `arb config set agent.security.sandbox.backend
      podman`. A root `sandbox.*` is DEPRECATED: it is written to
      `agent.security.sandbox.*` with a warning, never stored as its own key.

      permissions.mode          one of: #{Enum.join(@security_modes, ", ")}  (default: bypass)
        bypass  — headless-safe default; skips the interactive permission
                  classifier so a --print run can never freeze on a prompt.
                  Deny list is still enforced.
        auto    — classifier active (auto-accepts edits, can still pause to
                  ask); do NOT use for headless workers, only supervised runs.
        strict  — only explicitly allowed tools run; unlisted tools are denied.
      permissions.allow         list of operator-added allow rules (adapter-interpreted)
      permissions.deny          list of operator-added deny rules (adapter-interpreted)
      permissions.safe_defaults DEPRECATED / INERT — no longer narrows the
                                resolved set (bd-4420va: a pinned list used to
                                replace the baseline, so a workspace that
                                pinned it silently never got a category added
                                later). Still parsed without error for
                                backward compat, but has no effect. Use
                                permissions.safe_defaults_exclude instead.
      permissions.safe_defaults_exclude
                                list of baseline destructive-op categories to
                                turn OFF by name — the only supported way to
                                drop one, each one of:
                                #{Enum.join(@safe_default_categories, ", ")}
                                (default: []; every current category applies)
      sandbox.enabled           bool                                     (default: true)
      sandbox.filesystem        one of: #{Enum.join(@sandbox_filesystems, ", ")}       (default: worktree)
      sandbox.network           bool — false cuts network-egress tools   (default: true)
      sandbox.backend           one of: bwrap, auto, podman              (default: bwrap)
                                bwrap — every run on this machine in a linked worktree;
                                podman — every run in a rootless container on a private
                                clone (Claude and Codex only), here or on a node;
                                auto — placement decides first: a run placed on a cluster
                                node is podman on a private clone, a run placed on this
                                machine uses sandbox.local_backend (bwrap by default) with
                                the checkout it already has. A provider with no container
                                wrap point (agy) stays local and is never refused. Held only
                                when neither side has a slot (worker.placement still picks
                                the order: prefer_remote / prefer_local, or the one side
                                for remote_only / local_only). A resume keeps the layout of
                                the checkout that exists. Most restrictive wins across
                                layers: a repo can pin podman over a workspace auto, but
                                cannot loosen auto back to bwrap. Under auto reviewers
                                still run under sandbox.review_backend.
      sandbox.local_backend     one of: bwrap, podman — what auto runs on this machine
                                (default: bwrap)
      sandbox.review_backend    one of: bwrap, podman — reviewers and revise passes
                                (default: bwrap; never auto)

      DEPRECATED (backward compat only, do not use in new configs):
        - top-level security.mode (use agent.security.permissions.mode instead)
        - agent.config.security_mode (use agent.security.permissions.mode instead)

    git_credentials  (map — per-repo scoped git credentials for workers; G16, docs/git-credentials.md)
      Validated by Wardmast.Worker.GitCredential. No implicit fallback to the operator's
      own credentials: a repo with no entry is refused unless legacy_operator is true.
      legacy_operator   bool — workspace default: allow the operator's ambient credentials
      repos.<repo>      map, one entry per repo; the entry's own legacy_operator wins
        kind              deploy_key | token | github_app | gitlab_project_token | gitlab_bot_token (required unless only legacy_operator)
        key_secret        deploy_key: secret name holding the private key
        token_secret      token: secret name holding the token
        private_key_secret  github_app: secret name holding the App private key
        parent_token_secret  gitlab_project_token: secret name holding the parent personal access token (api scope; primary-only)
        expires_in_days   gitlab_project_token: minted token's expiry in days, 1-7 (default 2)
        secret            gitlab_bot_token: secret name holding the bot user's personal access token (Free tier; remote-carryable, weaker than gitlab_project_token)
        projects          gitlab_bot_token: extra owner/repo paths the bot may be a member of (the spawn's own repo is implied)
        expires_at        gitlab_bot_token: the PAT's expiry (YYYY-MM-DD), for doctor when GitLab cannot be asked
        app_id            github_app: App id
        installation_id   github_app: installation id
        host              git host (e.g. gitlab.com)
        username          username paired with a token
        remote            remote URL override
        api_url           forge API base URL override
        ca_cacertfile     gitlab kinds: PEM CA bundle path for a self-managed instance behind an internal CA
        legacy_operator   bool — this repo may use the operator's ambient credentials

    guardrails  (map — per-subject guardrail caps and ticket-permission bindings; bd-anwb0u)
      Tighten-only per workspace: it can only lower what the installation's subject
      rules (the guardrail_subjects table) assigned. A block with no subject rules
      behind it enforces nothing. Loosening it (or agent.security) is operator-only;
      a coordinator token may only tighten. Unknown keys are refused.
      subjects[]    list of caps: {match: {provider|family|model}, max_tier, min_mode,
                    egress, max_difficulty, spend: {action, tokens, wall_clock_s},
                    review: {cross_family, same_family_fallback, min_reviewer_tier}}
                    max_tier: quarantine | probation | trusted | privileged
      bindings      map permission-name -> {grant_by: operator|coordinator, min_tier,
                    enforced_read_only, tunnels, hosts, env_from_secret, ssh_key_secret,
                    token_secret, min_model_tier (a `blast:<name>` marker's floor)}
      defaults      {permissions: [name, …]} granted to every ticket by default
      repos.<repo>  {defaults, subjects} — the same shapes, scoped to one repo

    routing  (map)
      policy    one of: #{Enum.join(@routing_policies, ", ")}   (default: static)
      rules     map, policy-specific:
                  by_priority   — "P0".."P4" -> partial agent-config map
                  by_difficulty — "D0".."D5" -> partial agent-config map
                                  (default mapping: D0=economy/none, D1=economy/low,
                                   D2=standard/medium, D3=premium/high,
                                   D4=premium/max, D5=premium/max. D5 is the tier
                                   to point at a flagship model via tier_models.)
      base_policy         (by_budget only) "by_priority" | "by_difficulty" (default: by_priority)
      budget_usd_per_day  (by_budget only) number — degrades one model tier once
                          today's spend crosses this ceiling
      adapters            (round_robin only) list of partial agent-config maps,
                          cycled per dispatch
      provider_selection  "failover" | "most_quota" | "scored" (default: failover — today's
                          first-healthy agent.type). most_quota sends the
                          implementer to the workspace's implementer-allowed
                          provider account with the most quota headroom against
                          its pace, pins it on the task for every later
                          implementer role, and records the decision on each
                          run. Keep it OFF until the agy write jail lands.
                          scored routes like most_quota but also prices every
                          candidate (headroom ÷ expected draw, plus a priority-
                          weighted time term) — see scoring.mode.
      scoring.mode        "shadow" (default) | "enforce" — under scored, shadow
                          dispatches by most_quota and only records the scorer's
                          choice (routing_decision.shadow); enforce dispatches
                          by the scorer's order.
      scoring.time_weight map "P0".."P4" -> non-negative number: the weight of the
                          expected-time-to-merge term for a ticket's own priority
                          (default 0 for every priority).
      scoring.competence  bool (default: false) — under scored, use the hand
                          competence matrix to estimate expected draw and time
                          to close for each candidate model and task difficulty.
      scoring.allow_upgrade integer >= 0 (default: 0) — also offer the models of up to
                          this many tiers ABOVE the routing policy's (never below), so
                          work can reach a pool with room. Each is a candidate on its
                          own pool; an upgrade costs more per run, so leave 0 unless
                          a pool is routinely the one that's over its line.
      scoring.reviewer_coupling bool (default: false) — under competence, project
                          the cross-family reviewer and price review runs on the
                          projected reviewer's quota pool.
      grok.enabled        bool (default: false) — send D1 tickets to grok (free tier,
                          ~500K tokens/day). Applies under every policy and over
                          provider_selection; a caller-named provider still wins.
      grok.difficulties   list of 0..5 (default: [1]) — the difficulties grok takes
                          when grok.enabled is true.
      capability_gates    bool (default: false) — drop a candidate that lacks a required
                          capability (reason capability_missing) before quota is
                          weighed, in both routers and on the unrouted dispatch
                          path. A resume role requires `resume`; a repo adds more.
                          The matrix is code defaults plus an operator-owned
                          installation override.
      repos.<repo>.requires  list of capabilities (resume, async_verification) every
                          dispatch for that repo requires of its provider, e.g.
                          a repo whose suite takes minutes: ["async_verification"].
      floors.repos.<repo>.min_model_tier  economy | standard | premium | flagship —
                          the blast-radius floor: a task in that repo never routes
                          below this tier, even when a rule or a Stage 3 canary
                          assigns a lower one (the tier is clamped up, the run is
                          recorded floor_clamped, and Canary.Metrics leaves it
                          out); a pinned model below it is dropped (below_floor)
                          or the dispatch refused. Operator-owned: the Loop never
                          writes it. Absent means no floor.
      floors.policy_floor  bool (default: false) — the router drops (below_floor) a
                          candidate whose model is below the tier the routing policy
                          chose, so choosing among accounts can't buy quota with
                          quality.

    review_scope  (map) — how deep external PR reviews go
      default         the default review scope when none is requested
      sensitive_globs list of path globs that always get a full review

    review / review_gate  (map)
      required    bool — whether a review round gates completion
      max_rounds  positive integer — caps difficulty-derived round count (min wins)
      require_ci_green  bool — (review only, bd-cut6uv) the ReviewGate waits for CI
                  to be green on the exact head SHA before it dispatches a reviewer,
                  and the reviewer skips the full test suite. Red CI re-runs the
                  failed jobs once (green on the re-run is recorded as a flake),
                  then goes to a fix pass; CI that never reports within
                  merge.watchdog_max_polls falls back to a reviewer that runs the
                  tests. Default: on for a github/gitlab merge strategy, off for
                  direct. Per-repo override: review.repos.<repo>.require_ci_green.
      defer_post_merge_criteria  bool — (review only, bd-49r9ns) when the reviewer
                  APPROVEs and every unmet criterion is tagged [DEFERRED] (only
                  verifiable after merge/deploy), every other criterion is MET and
                  CI is green on the reviewed head, the ReviewGate approves: the
                  criteria are appended to the ticket's deployment_notes and
                  verify_after_deploy is set. [NEEDS-COORDINATOR-PREMERGE], a bare
                  [NEEDS-COORDINATOR] or any untagged [NOT MET] still parks.
                  Default: on; set false to have a human look first (the review
                  parks as before). Per-repo override:
                  review.repos.<repo>.defer_post_merge_criteria.
      max_commits_behind  non-negative integer — (bd-8slhrb) a ReviewGate gate no
                  longer merges + pushes origin/<target> into a branch that is
                  merely behind (that started a full CI pipeline per gate); the
                  reviewer diffs against merge-base(HEAD, origin/<target>). The
                  target is merged only when it is MORE than this many commits
                  ahead of the branch (or the branch conflicts, which escalates).
                  0 disables. Default: 100. Per-repo: review.repos.<repo>.max_commits_behind.
      max_hours_behind  non-negative integer — merge the target once its tip is
                  MORE than this many hours newer than the branch's fork point.
                  0 disables. Default: 0. Per-repo: review.repos.<repo>.max_hours_behind.

    notes_gate  (map — the research-directive notes gate, bd-4qjl0q)
      nudge_cap   non-negative integer — send-backs a research worker gets for
                  signalling done with blank `notes` before the gate escalates
                  to the coordinator. 0 escalates on the first trip. (default: 2)

    review_automation  (map)
      default          one of: #{Enum.join(@review_automation_modes, ", ")}
                       (report_only is an alias of propose; flag is an alias of notify;
                        off is an alias of never/disabled — refuses to dispatch a
                        reviewer at all, force: true overrides a single dispatch)
      auto_authors     list of strings — PR authors that always get "auto"
      repo_overrides   map, repo name -> one of the modes above

    quota  (map — quota-aware dispatch throttle)
      on_exhaustion       one of: #{Enum.join(@quota_modes, ", ")}
      overage_alert_usd   positive number (or its JSON string form)
      throttle_threshold  number in (0, 1] — primary (5h/session) window ceiling.
                          INERT for Claude: Anthropic retired the 5h window, so
                          weekly_threshold gates it. Still accepted, never rejected.
                          (default: 0.85)
      weekly_threshold    number in (0, 1] — 7d/weekly window ceiling
                          (default: 0.90; higher than the 5h ceiling because
                          the weekly window resets at most once a week, so
                          holding early parks the fleet for days)
      weekly_warning_policy  one of: ignore, hold — what a 7d `allowed_warning`
                          does. Default `ignore`: the warning tier is advisory,
                          `weekly_threshold` is the control. `hold` treats the
                          warning like a reject. A 7d `rejected` always holds
                          either way.
      threshold_mode      one of: flat, paced — paced makes the ceiling follow the
                          window (see pace_curve). The workspace side may only
                          tighten the account's: min(account, workspace) at the
                          moment of the check.
      paced_floor, weekly_paced_floor
                          number in (0, 1] — the paced line's value at the reset
                          (primary window / 7d window).
      pace_curve          one of: plateau, ramp — the paced line itself. plateau
                          (default) is max(floor, elapsed); ramp is
                          floor + (1 - floor) * elapsed, rising from the floor
                          to 1.0 at the reset with no flat stretch.
      daily_burn_cap      number in (0, 1] — optional rolling-24h burn governor:
                          the most of the 7d window that may be used in any 24
                          hours. Unset = off. Tighten-only: min(account,
                          workspace). A P0-exempt dispatch is never held on it.
      daily_burn_cap_mode one of: shadow, enforce (default shadow). shadow only
                          measures and reports ("would have held" in the
                          admission shadow report); enforce holds dispatch at
                          the cap and shrinks the seat budget to fit it. Either
                          side saying enforce enforces.
      pace_exempt_priority  0–4 or "none" — narrows the account's P0 pace
                          exemption (the account's `pace_exempt_priority`
                          grants it; a workspace can only narrow it, never
                          grant it). "none" switches it off here.
      pace_exempt_threshold, weekly_pace_exempt_threshold
                          number in (0, 1] — lowers the account's primary (inert for Claude) / 7d
                          exempt cap, the ceiling an exempt dispatch may lift
                          the paced line to. Never raises it; never above the
                          flat ceiling.

    worker  (map — how a worker checkout is provisioned, bd-2jerqw)
      placement       "local_only" (default — every run stays on this machine),
                      "prefer_remote" (the podman-backed Claude implementer
                      goes to an enrolled node with a free slot, else runs
                      here), "prefer_local" (runs here while this machine has
                      a free slot, overflows to a node only when it is full)
                      or "remote_only" (never here: held when no node has a
                      free slot). Reviewers, fix/conflict passes, other
                      providers and bwrap-jailed runs always stay local
                      whatever this says, except under
                      agent.security.sandbox.backend "auto", where placement
                      decides the backend: a node runs podman on a private
                      clone, this machine runs sandbox.local_backend (bwrap
                      by default). See `arb node`.
      placement_nodes list of node selectors — with prefer_remote / remote_only,
                      only matching nodes are considered: "name:<node>",
                      "label:<k=v>" or "kind:<cluster,machine>" (bare "machine",
                      "k=v" or a node name also work). Unset (default): any node.
                      A remote_only run with no allowed node free is held with a
                      reason naming the allowlist. `arb server doctor` shows the
                      effective set.
      seed_paths      list of repo-relative paths — copied (cp -a --reflink=auto,
                      never symlinked, so a worker's build cannot write through
                      to the source repo or race a sibling) from the source repo
                      into each new worktree, when present there and not yet in
                      the worktree. Unset: the built-in set (deps/*, plus
                      _build/{test,dev}/lib/<name> where deps/<name> exists).
                      Set: the list REPLACES that set, so restate "deps" if you
                      still want it. Absolute, `..` and `.git` entries are
                      skipped with a warning.
      prepush_check   shell command run in the worker's checkout by the commit
                      gate before anything is pushed or a PR opened — for the
                      main run, review fix rounds and CI fix passes (bd-28c6qo).
                      Non-zero exit: its output goes back to the same worker
                      session and nothing is pushed. Unset: no check.
                      e.g. "mix precommit && mix audit"
      prepush_check_timeout_seconds
                      positive integer — default 1200. Size for the slowest
                      step (dialyzer on a cold PLT is ~7 min; seed priv/plts).
      prepush_check_on_timeout
                      "proceed" (default — a timeout says nothing about the
                      code, so the push goes ahead and CI is the backstop) or
                      "fail" (treated like a failed check). An infra error
                      (no worktree, command not found) always proceeds.
      pre_push_checks "arbiter" (the built-in recipe: format, compile warnings,
                      credo on touched files, doc/catalog drift tests, tests
                      mapped from changed modules) or a list of steps
                      {name, cmd, timeout_s (default 120), scope: "all" |
                      "touched"} the commit gate runs in the run's own sandbox
                      before anything is pushed (bd-8wdrql). A "touched" step
                      may use {files}, {elixir_files}, {credo_files}, {test_files} in cmd and
                      is skipped when they expand to nothing. A red step goes
                      back to the same worker session; overrides prepush_check.
      pre_push_budget_seconds
                      positive integer — total time for all steps (default 180).
      pre_push_max_attempts
                      non-negative integer — send-backs before the run escalates
                      (default 2).
      image           map — which worker image a repo's remote runs use (KH11,
                      docs/design/remote-workers.md §20.9). Set under
                      worker.repos.<repo>.image, or worker.image for every repo;
                      the repo's block wins key by key. Nothing set = today.
                        source           "auto" (default: the default branch's
                                         .arbiter/Containerfile when committed, else the
                                         generated toolchain image), "containerfile"
                                         (insist on it), "generated" (ignore it) or
                                         "prebuilt" (an image the repo's CI builds,
                                         FROM ghcr.io/<owner>/wardmast-worker-base,
                                         labelled arbiter.runtime-contract=1; needs
                                         ref; the primary resolves it to a digest,
                                         refuses one whose
                                         org.opencontainers.image.revision is not an
                                         ancestor of the default branch tip, and
                                         overlays the CLI and seed layers) (KH14)
                        ref              prebuilt only, per repo only: image reference
                                         (a tag or @sha256:...); read with the repo's
                                         credentials_ref when its host is registry's
                        registry         host[:port][/path] Wardmast pushes this repo's
                                         images to
                        credentials_ref  "secret:<key>" — workspace secret holding the
                                         push credential, as "user:password" (the
                                         token is the password); none = anonymous
                                         push. Belongs to the registry it is set
                                         beside: a repo with its own registry does
                                         not inherit the workspace's.
                        pull_credentials_ref
                                         "secret:<key>" — a READ-ONLY token as
                                         "user:password" (e.g. a deploy token with
                                         read_registry) that a machine node is handed
                                         for one pull of the published image under
                                         nodes.registry_pull_* (SI4); never
                                         the credentials_ref secret. Per repo it goes
                                         to any node; workspace-wide only to a node
                                         whose pin admits the workspace. Unset (and
                                         no nodes.registry_pull_* for nodes.registry)
                                         = machine nodes build from a plan.
                        public_ok        true to push to a registry that answers
                                         anonymous reads (default false: the
                                         publisher refuses it, images carry the
                                         real provider CLI)
                        seed             prebuilt only: "primary" (default; the primary
                                         seeds deps/_build over the image), "image"
                                         (CI seeded /opt/arbiter/seed and labelled the
                                         image arbiter.seed-lock=<sha256 of mix.lock>;
                                         a stale lock falls back to primary) or "none"
                        seed_env         map of non-secret KEY: value strings added to the
                                         deps seed job's environment (bd-175f0r). The seed
                                         job runs with the host env scrubbed; the image's
                                         own declared ENV keys are carried automatically,
                                         so use this for keys config/runtime.exs needs
                                         that the image does not declare. Never put secrets here.
                      Images always go to <registry>/<repo>/worker, one repository per
                      repo; there is no shared <registry>/worker.
                      Registry resolves repo -> workspace -> the install-wide
                      nodes.registry setting (KH12). `arb doctor` shows an `image <repo>`
                      row for each prebuilt repo.
      visual_baselines
                      map — refresh stale Playwright-style reference images without
                      an agent (bd-9obzu9, docs/visual-baseline-refresh.md). When a
                      red head's ONLY failed job is `job` and the failure is main's
                      drift (not the branch's own work), Wardmast downloads the job's
                      artifacts, overwrites just the failing snapshots' baselines,
                      commits and pushes; the new head goes back through review.
                        job              required: the CI job that takes the screenshots
                        baseline_dir     required: repo-relative dir holding the baselines
                        artifact         GitHub only: the Actions artifact the job uploads
                        artifact_path    dir inside the archive with the actual images
                                         (default: its root)
                        actual_suffix    default "-actual.png"
                        baseline_suffix  default ".png"; <name><actual_suffix> in the archive
                                         replaces <baseline_dir>/**/<name><baseline_suffix>
                        layout           "default" or "playwright": baselines are
                                         <arg>-<project>-<platform>.png, project read from the
                                         results dir name; platform default "linux"
                        ignore_paths     globs of repo files that never render a page; any
                                         other own change since the last green visual run
                                         blocks the refresh
                        max_snapshots    default 50
                      Set under worker.repos.<repo>.visual_baselines (merged over a
                      workspace-level worker.visual_baselines). Unset: off.
      screenshots     map — before/after UI screenshots for a ticket's PR
                      (docs/design/ui-screenshot-capture.md §6). Set under
                      worker.repos.<repo>.screenshots, merged key-by-key over a
                      workspace-level worker.screenshots (repo keys win; env,
                      viewports, themes, seeds, limits merge by key). Unset, or
                      enabled=false: off. Unknown keys and bad values are refused.
                        enabled          default true when the block is present
                        ui_paths         required, non-empty globs (`*`, `**`, `?`); a
                                         diff touching one makes the ticket UI work
                        ignore_paths     globs subtracted from ui_paths
                        plan_required    default true: a UI diff needs a valid
                                         .arbiter/screenshots.json (or an explicit skip)
                        default_routes   paths shot when plan_required is false
                        start_cmd        required unless preview.command is set (inherited)
                        setup_cmd        inherits preview.setup
                        seed_cmd         runs after setup on every boot
                        seeds            map name -> command, picked by plans
                        port_env         default "PORT"
                        port_range       default "30000-31999"; never the worker range
                        base_url         default "http://127.0.0.1:{{port}}"; loopback only
                        env              map of variables; no proxy vars, no scrubbed
                                         credential keys, no non-loopback URLs
                        ready            {path "/", timeout_seconds 120 (max 3600),
                                         expect "below_500"|"2xx"}; path/timeout inherit
                                         preview.ready_path/ready_timeout
                        login            {kind "none"|"form"|"cmd", default_persona,
                                         personas, ...}: form takes path, username_selector,
                                         password_selector, submit_selector, ready_selector
                                         (optional; awaited before filling, default the
                                         LiveView socket), success and a
                                         personas map of FIXTURE credentials; cmd takes cmd
                                         (may use {{persona}}) and a personas name list.
                                         success = {path_not: "/login"} (the browser left
                                         that path) and/or {url_not_contains: "/sign-in"}
                                         (its URL lacks that text); every one given must
                                         hold after the form is submitted, else the shot
                                         fails (default: path_not = login.path). Each condition
                                         must be false on the sign-in page itself (a URL
                                         text its own URL lacks, like error=, is no condition;
                                         one it already satisfies is refused at shot time). Any
                                         other shape is refused. Form logins need the CDP shooter
                        viewports        map name (^[a-z0-9-]{1,20}$) -> {width 200-3840,
                                         height 200-4000, device_scale_factor 1-3};
                                         defaults desktop and mobile
                        default_viewports  default ["desktop"]
                        themes           map name -> {color_scheme, local_storage, query};
                                         defaults light and dark
                        default_themes   default ["light"]
                        fixture_check    {marker: {path, contains, auth?}} proving fixture
                                         data before any shot: with a login it is checked in
                                         the logged-in browser (after login/post_login_path,
                                         final 200 on the path, no redirect away); without
                                         one, or with auth: false, by an anonymous GET
                        deny_patterns    extra regexes for the DOM text scan
                        fixture_email_domains  default example.com/.org/.net, test, invalid,
                                         localhost
                        limits           max_shots 20, max_images 40, max_image_bytes,
                                         max_capture_bytes, setup_seconds, seed_seconds,
                                         shot_seconds, budget_seconds (max 3600), memory
                                         ("4g", max 16g), cpus, max_captures_per_ticket 3
                                         (capture attempts that booted the app, per ticket)
                        hosting          {github {mode "assets_branch", branch},
                                         public_repo_ok false, retention_days 90}
                        attach           default true: also store on the ticket
                        sandbox          {readonly_paths [...]}: what the capture sandbox
                                         shows of the host beyond /usr, /bin, /sbin, /lib*,
                                         /etc, the checkout and the boot's scratch (a
                                         toolchain, a dependency cache), read-only; absolute
                                         or ~/ paths, never the home directory or above
                        services         map name (^[a-z][a-z0-9-]{0,15}$) -> {image, port,
                                         env, command, ready, socket}: a container Wardmast
                                         starts fresh for EVERY boot (before and after get
                                         their own) with podman --network none, and removes
                                         after it (also on failure, timeout and shutdown).
                                         image (required) as given (pin a digest); port
                                         (required, 1024-65535, outside port_range) is where
                                         it listens in its container and where the app
                                         reaches it: 127.0.0.1:<port> inside the sandbox;
                                         env literal strings; command argv after the image;
                                         ready {cmd [argv] exec'd in the container until it
                                         exits 0 | tcp true (default: the port accepts),
                                         timeout_seconds 60 (max 600)}; socket: a path under
                                         /run/ or /tmp/ of the sandbox where it also shows
                                         as a Unix socket. A service that does not start or
                                         get ready fails the boot (boot_failed, with its
                                         log tail). Needs podman, nsenter and socat
                        deps             {mix false}: true fetches the Mix deps of a
                                         default-branch mix.lock into a read-only cache
                                         (mix deps.get + deps.compile + the esbuild/tailwind
                                         installers, network on, trusted code only) and
                                         points every boot at it: MIX_DEPS_PATH, MIX_HOME,
                                         HEX_HOME, HEX_OFFLINE=1, ELIXIR_MAKE_CACHE_DIR,
                                         RUSTLER_PRECOMPILED_GLOBAL_CACHE_PATH,
                                         MIX_ESBUILD_PATH, MIX_TAILWIND_PATH (env may not set
                                         them). A head whose mix.lock differs is skipped
                                         (deps_changed): its code never runs with network.
                                         mix_env (^[a-z][a-z0-9_]{0,31}$; default the
                                         MIX_ENV in env, else dev) is the env the seed
                                         compiles under, which the boot must use too; env
                                         (map of literal strings, merged over env's own
                                         placeholder-free values) is what the seed's
                                         config/runtime.exs needs (DATABASE_URL,
                                         SECRET_KEY_BASE). The seed gets nothing else of
                                         yours: no operator secret, no scrubbed credential,
                                         no proxy, no PATH/HOME/MIX_* name (unknown keys
                                         refused)
                      start_cmd, setup_cmd, seed_cmd, seeds and env values may use {{port}},
                      {{role}} (before/after), {{scratch}}, {{checkout}}, {{task_id}}.
                      Every command and the browser run in a bwrap sandbox with no network
                      (no host loopback, no external host) and HOME in the boot's scratch; a
                      host without a working bwrap, perl and socat skips the capture
                      ("capture needs a sandbox"), never runs it unsandboxed.
      preview         map — start a ticket's checkout as a running app, on a port
                      Wardmast allocates, to see what a worktree is doing
                      (`arb preview start <ticket>`, the dashboard Preview
                      button; docs/app-preview.md). Set under
                      worker.repos.<repo>.preview, merged over a workspace-level
                      worker.preview. Unset: no preview for the repo.
                        command            required: the startup script, run from the
                                           checkout root (`mix phx.server`, `bin/dev`)
                        setup              run once per preview checkout before the
                                           first start (`mix deps.get && mix ecto.setup`)
                        port_env           variable set to the port (default "PORT")
                        env                map of extra variables
                        ready_path         path probed before the URL is reported
                                           (default "/"; any HTTP answer below 500)
                        ready_timeout      seconds to wait for it (default 60, max 3600)
                        port_range         "lo-hi" or [lo, hi] (default 31000-31999);
                                           ports come from here only, one lease per
                                           preview, never the server's own port or the
                                           worker dev-server range 20000-29999
                        idle_ttl_seconds   stop a preview untouched this long (default 7200)
                      command, setup and env values may use {{port}}, {{task_id}},
                      {{checkout}} and {{host}} (127.0.0.1).
      repos           map, repo name -> {seed_paths, image, prepush_check,
                      prepush_check_timeout_seconds, prepush_check_on_timeout,
                      pre_push_checks, pre_push_budget_seconds,
                      pre_push_max_attempts, visual_baselines, screenshots, preview, max_concurrent,
                      ci_backpressure, hold_on_target_red},
                      deep-merged over the workspace-level value (per-repo wins)
                      max_concurrent (per repo only) is a positive integer, unset
                      by default: the most implementer runs (the implementer,
                      a fix round, a CI fix pass, a conflict pass; never a
                      reviewer) in that repo at once. It holds a fresh
                      dispatch, never a follow-up, and only under
                      DC8's seat admission (DC9).
                      ci_backpressure (per repo only) is a map, unset by default:
                        max_pending              hold at this many pending MR pipelines
                        max_oldest_pending_min   hold once the oldest has waited longer
                      (either alone, or both; positive integers). While the repo's
                      forge CI queue is over a threshold the scheduler starts no NEW
                      implement run for it (`held — CI saturated (6 pending, oldest
                      42m)`); fix passes, review fix rounds, merges and P0 tickets are
                      not held. It lifts when the queue drains; a failed forge poll
                      holds nothing. GitLab pending/created/waiting_for_resource
                      merge-request pipelines, GitHub queued pull-request runs.
                      Shown in scheduler_status as ci_backpressure.
                      hold_on_target_red (per repo only, local patch) is a boolean,
                      off by default: while the repo's target branch (merge.base)
                      has a red pipeline (the target_red_* rules) the scheduler
                      starts no NEW implement run for it (`held — target branch
                      red (…)`); fix passes, review rounds, merges and P0 tickets
                      are not held. Shown in scheduler_status as target_red_hold.

                      umbrella:    ["deps", "_build/test/lib", "_build/dev/lib", "priv/plts"]
                      single app:  ["deps", "_build/test", "_build/dev", "priv/plts"]

    attention  (map — coordinator-first escalation limits, bd-8nlez1)
      coordinator_limit_minutes  non-negative integer — a coordinator-owned
                          attention item left unresolved this long is handed
                          to the operator, noted "coordinator did not resolve
                          within <limit>". 0 turns it off.   (default: 240)
      run_crashed_max_resumes    non-negative integer — a run_crashed item whose
                          ticket was already resumed this many times out of a
                          failed run goes to the operator. 0 turns it off.
                                                              (default: 3)

    loop  (map — the loop-engineering review pipeline; see docs/loop-review.md)
      evidence_bar  (map) — how much evidence a finding needs before it is
                    proposed rather than filed as a hypothesis
        min_incidents       positive integer                        (default: 3)
        min_distinct_tasks  positive integer                        (default: 2)
      ci            (map) — the CI section of `arb loop analyze` (bd-cuu8n3)
        lint_share_threshold  number in (0, 1] — a repo whose lint share of CI
                    fix_passes exceeds this gets a repo_doc_patch proposal
                    ("run <check command> before push")       (default: 0.3)
        min_fix_passes  positive integer — fix_passes a repo needs in the
                    window before its lint share is judged      (default: 3)
        check_commands  map of repo => command the proposal names; otherwise
                    derived from the repo's red lint-job names
      autonomous_routing_enabled  bool — OFF on every workspace by default. Set
                    true to let Wardmast apply one already-proposed routing-tier
                    adjustment on its own, to half of this workspace's
                    dispatches, and revert it automatically if first-pass review
                    convergence regresses. Nothing else is ever auto-applied.
                    Unset (or set false) to stop it, effective on the next
                    dispatch even mid-canary.
      canary_auto_promote         bool (default: true). Set false and a passing
                    canary no longer writes routing.rules: the coordinator is
                    mailed the per-arm stats once and the proposal stays
                    :proposed for `arb loop apply <id>` / `arb loop reject <id>`.
                    A regressing canary is still reverted automatically.
      canary_min_dispatches       integer >= 20 — canary-arm dispatches required
                    before any verdict. May be raised, never lowered.
      canary_regression_tolerance number in 0..0.5 — how far below the control
                    arm's first-pass convergence the canary may sit without
                    being reverted                                (default: 0.0)
      canary_max_age_days         integer 1..90 — a canary that has not reached
                    canary_min_dispatches by then expires: the rule is dropped,
                    the proposal soft-rejected, the operator mailed (default: 14)
      canary        (map) — written and removed by Wardmast itself while a canary
                    runs; not meant to be hand-edited

    standing_orders  (list) — surfaced in `arb prime` AND injected into worker prompts
      list of short imperative strings (or {"title","detail"} objects), shown
      high in `arb prime`'s briefing for the coordinator and rendered under a
      "Workspace standing orders" heading into the prompt of every worker that
      acts on a ticket (implement/resume, fix pass, conflict resolve, review and
      revise). A digest of exactly that text is recorded on each `worker_runs`
      row as `standing_orders_digest`. Only these workspace-global orders are
      injected; repo-scoped ones (below) stay coordinator-facing. Manage with
      `arb workspace standing-order ls|add|rm`.
      Workspace-global — `arb prime` shows them for any repo. For an order that
      only applies to one repo, scope it under `repo_paths.<repo>.standing_orders`
      instead (see below), or manage it with
      `arb workspace standing-order ls|add|rm --repo <name>` (`--rig` is
      accepted as a deprecated alias for `--repo`).

    repo_paths  (map)
      repo name -> local worktree root path used to resolve a dispatch's working dir.
      An entry may be a bare string path, or a map carrying:
        path             string — the worktree root (required in map form)
        target_branch    string — base branch for this repo, overriding "main"
        standing_orders  list — orders scoped to this repo only, surfaced in
                          `arb prime` (coordinator-facing only, not injected into worker prompts)
                          alongside the workspace-global ones. Manage with
                          `arb workspace standing-order add --repo <name>`.

    default_repo  (string)
      One of the `repo_paths` keys. The repo a new issue is assigned when it
      names none and the workspace has more than one repo (bd-9dwbvt), and the
      repo dispatch falls back to for an otherwise ambiguous run (bd-5pctey).
      Unnecessary in a single-repo workspace. Without it, a multi-repo
      workspace REFUSES to create an issue that names no repo.

    pr_patrol  (map)
      enabled              bool — master switch; false makes PRPatrol file no
                           follow-ups and dispatch nothing for this workspace
                           (`arb server doctor` flags it)             (default: true)
      author_logins        whose PRs/MRs PRPatrol acts on. Unset (the default):
                           only PRs Wardmast opened — one linked to a Wardmast
                           ticket, or authored by our_login. A list of forge
                           logins: only PRs by those authors. "*" (or a list
                           containing "*"): every open PR/MR, whoever wrote it.
                           A follow-up worker only pushes to a PR whose author
                           is in scope; on any other it may reply/comment but
                           its push is refused and the reason recorded
      resolve_bot_threads  bool — resolve addressed bot/automated-reviewer review
                           threads (e.g. Copilot) after the follow-up worker
                           replies                                    (default: true)
      resolve_human_threads  bool — resolve addressed HUMAN-reviewer review
                           threads after the follow-up worker replies; left
                           false by default so a human confirms their own
                           threads                                    (default: false)
      our_login            string — the fleet's own forge login, used to detect
                           review threads we've already answered so PRPatrol
                           doesn't re-file a follow-up for one forever; falls
                           back to review_patrol.our_login if unset, and if
                           neither is set PRPatrol can't tell its own replies
                           apart from anyone else's

    review_patrol  (map)
      our_login  string — the fleet's own forge login, used to filter PR review
                threads down to the ones we participated in
      repos     (map) per-repo overrides keyed by repo name:
        <repo>.doc_paths_are_code  true | [glob, ...] — ReviewPatrol's "approval
                stands" skip treats doc/test-only pushes as non-invalidating; set
                this on a repo whose deliverable IS docs (a specs repo) so its
                markdown/doc paths count as reviewable scope. `true` covers every
                doc file; a glob list (e.g. ["openspec/**"]) covers matching
                paths only. Unset (default): doc paths never invalidate.

    Secrets referenced by any `credentials_ref: "secret:<key>"` above are managed
    with `arb workspace secret set|rm|ls` — values are never echoed back.
    """
  end
end
