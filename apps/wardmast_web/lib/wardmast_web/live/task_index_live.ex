defmodule WardmastWeb.TaskIndexLive do
  @moduledoc """
  Index of every directive (task) at `/tasks`. Review engagements
  (`Issue.engagement?`) are not directives and are never listed — they live on
  `/reviews`; `/tasks/:id` still resolves one.

  Lists directives under one lifecycle-state tab (open — the default, every
  state but closed — then backlog / queued / active / merging / verifying /
  closed / all), a text search, and a combinable set of filters (workspace,
  type, priority up front; difficulty, repo, parent epic behind "More
  filters"), paginated with offset/limit. The default sort is by status —
  active, merging, verifying, queued, backlog, closed (`Issue.state_rank`),
  then priority, then most recently updated — and updated / created /
  priority / difficulty stay selectable. Every active filter shows as a
  removable chip, with a "Clear all". Every bit of that state — tab, search,
  filters, sort, page — round-trips through the URL query string via
  `push_patch`, so a filtered view is shareable and survives reload. The old
  `stage=backlog|ready` param still resolves to the matching state tab.
  Re-renders live on `:task_lifecycle` events so a transition shows up
  without a refresh.

  The "New ticket" action navigates to the standalone `/tasks/new` create
  screen (`WardmastWeb.TaskNewLive`) rather than opening an inline form here.

  ## Filtering strategy

  Every filter is pushed into the `Ash.Query` (see `refresh/1`) rather than
  applied in-memory, so `Paging.paginate/2`'s LIMIT/OFFSET stays correct
  under any combination. Text search matches id, title, and description
  substrings via SQLite's `LIKE` (case-insensitive for ASCII by default —
  same precedent as `AuditLogLive`'s `subject:` clause). The parent-epic
  filter is the one exception worth calling out: it resolves the epic's
  `:parent_of` children (or every parented issue, for "no parent") into an
  id list first, then filters `id in ^ids` / `id not in ^ids` — still a real
  SQL `IN` clause, just built from a precomputed list rather than a joined
  subquery, since AshSqlite has no cross-resource `exists` filter here.
  """

  use WardmastWeb, :live_view

  alias Wardmast.Tasks.{Dependency, Issue, Lifecycle, Workspace}
  alias WardmastWeb.Paging
  require Ash.Query
  require Logger

  @tasks_topic "tasks"

  # "Open" (every state but closed, the default) first, then one tab per
  # lifecycle state (`Lifecycle.states/0`) in lifecycle order, then "All".
  # The value is the literal state — it is what lands in the URL and the
  # query filter. State is chosen here and nowhere else.
  @state_values Enum.map(Lifecycle.states(), &Atom.to_string/1)
  @filter_tabs [%{label: "Open", value: "open"}] ++
                 Enum.map(@state_values, &%{label: String.capitalize(&1), value: &1}) ++
                 [%{label: "All", value: "all"}]

  @sorts ~w(status updated created priority difficulty)a
  @sort_values Enum.map(@sorts, &Atom.to_string/1)
  @sort_labels %{
    status: "Status",
    updated: "Last updated",
    created: "Newest first",
    priority: "Priority",
    difficulty: "Difficulty"
  }

  @issue_types Issue.issue_types()
  @priorities 0..4
  @difficulties 0..5

  @default_filters %{
    state: :open,
    q: "",
    workspace: nil,
    type: nil,
    priority: nil,
    difficulty: nil,
    repo: nil,
    epic: nil,
    sort: :status
  }

  # Filters behind the "More filters" disclosure. The panel opens itself
  # whenever one of them is set, so an active filter is never hidden.
  @more_filter_keys [:difficulty, :repo, :epic]
  # Every filter that shows as a removable chip, in display order. State has
  # the tabs and sort is not a filter, so neither is a chip.
  @chip_keys [:q, :workspace, :type, :priority, :difficulty, :repo, :epic]

  @impl true
  def mount(_params, _session, socket) do
    live? = connected?(socket)
    if live?, do: Phoenix.PubSub.subscribe(Wardmast.PubSub, @tasks_topic)

    # Both the filter-option lists (workspaces/epics/repos) and the result
    # page arrive by `start_async/3` on the connected mount only: the dead
    # render reads nothing and draws a loading state (bd-y9civj).
    socket =
      socket
      |> assign(:issue_label, "ticket")
      |> assign(:filter_tabs, @filter_tabs)
      |> assign(:sort_options, Enum.map(@sorts, &{@sort_labels[&1], Atom.to_string(&1)}))
      |> assign(:issue_types, @issue_types)
      |> assign(:priorities, @priorities)
      |> assign(:difficulties, @difficulties)
      |> assign(:workspaces, [])
      |> assign(:epics, [])
      |> assign(:repos, [])
      |> assign(:filter_options_loaded?, false)
      |> assign(:more_filters_open?, false)
      |> assign(:filter_options_error, nil)
      |> assign(:tasks, [])
      |> assign(:page, 1)
      |> assign(:total_pages, 1)
      |> assign(:total_count, 0)
      |> assign(:tasks_loaded?, false)
      |> assign(:tasks_loading?, false)
      |> assign(:tasks_stale?, false)
      |> assign(:tasks_error, nil)

    socket = if live?, do: fetch_filter_options(socket), else: socket

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = parse_filters(params)
    page = Paging.parse_page(params)

    socket =
      socket
      |> assign(:f, filters)
      |> assign(:form, to_form(filter_form_params(filters)))
      |> assign(:page, page)
      |> assign(
        :more_filters_open?,
        socket.assigns.more_filters_open? or more_filters_set?(filters)
      )

    socket = if connected?(socket), do: fetch_tasks(socket), else: socket

    {:noreply, socket}
  end

  @impl true
  def handle_event("filter", params, socket) do
    params = Map.put(params, "state", Atom.to_string(socket.assigns.f.state))
    {:noreply, push_patch(socket, to: task_path(parse_filters(params), 1))}
  end

  def handle_event("toggle_more_filters", _params, socket) do
    {:noreply, update(socket, :more_filters_open?, &(not &1))}
  end

  def handle_event("retry_filter_options", _params, socket) do
    {:noreply, fetch_filter_options(socket)}
  end

  def handle_event("retry_tasks", _params, socket) do
    {:noreply, socket |> assign(:tasks_error, nil) |> fetch_tasks()}
  end

  # Any task transition can change which rows belong on the current page;
  # re-read the page in place (same filters + page).
  @impl true
  def handle_info({:task_lifecycle, _event, _issue}, socket) do
    {:noreply, fetch_tasks(socket)}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:filter_options, {:ok, options}, socket) do
    {:noreply,
     socket
     |> assign(:workspaces, options.workspaces)
     |> assign(:epics, options.epics)
     |> assign(:repos, options.repos)
     |> assign(:filter_options_loaded?, true)
     |> assign(:filter_options_error, nil)}
  end

  def handle_async(:filter_options, {:exit, reason}, socket) do
    Logger.error("TaskIndexLive: loading filter options failed: #{inspect(reason)}")
    {:noreply, assign(socket, :filter_options_error, describe_exit(reason))}
  end

  # A stale result belongs to filters/page that are no longer current — a
  # newer request was already queued behind this one while it was in
  # flight (see `fetch_tasks/1`'s coalescing clause). Applying it would
  # snap `@page`/`@f` back to what they were when this read started,
  # fighting the URL the user already navigated to (bd-y9civj). Drop it and
  # let `tasks_read_done/1` fire the queued refetch against the current
  # assigns instead.
  def handle_async(:tasks, {:ok, _result}, %{assigns: %{tasks_stale?: true}} = socket) do
    tasks_read_done(socket)
  end

  def handle_async(:tasks, {:ok, result}, socket) do
    socket
    |> assign(:tasks, result.entries)
    |> assign(:page, result.page)
    |> assign(:total_pages, result.total_pages)
    |> assign(:total_count, result.total_count)
    |> assign(:tasks_loaded?, true)
    |> assign(:tasks_error, nil)
    |> tasks_read_done()
  end

  # Same coalescing: an error for a superseded request isn't worth
  # flashing to the user when a fresher read is about to fire anyway.
  def handle_async(:tasks, {:exit, reason}, %{assigns: %{tasks_stale?: true}} = socket) do
    Logger.error("TaskIndexLive: loading tasks failed (superseded, retrying): #{inspect(reason)}")
    tasks_read_done(socket)
  end

  # A read that fails must not take the page down. Whatever list is on
  # screen stays there — the skeleton on a first load, the last good read on
  # a refresh — under an error that says so.
  def handle_async(:tasks, {:exit, reason}, socket) do
    Logger.error("TaskIndexLive: loading tasks failed: #{inspect(reason)}")

    socket
    |> assign(:tasks_error, describe_exit(reason))
    |> tasks_read_done()
  end

  defp describe_exit({%{__exception__: true} = error, _stacktrace}), do: Exception.message(error)
  defp describe_exit(reason), do: Exception.format_exit(reason)

  # ---- data ----

  defp fetch_filter_options(socket) do
    start_async(socket, :filter_options, &run_filter_options_load/0)
  end

  # The task is linked to this view, so a tab closed mid-read would kill it
  # mid-query — and a DB client that dies holding a checkout costs the pool
  # that connection (under test, the one shared sandbox connection,
  # bd-5scl0c). Trapping turns the view's exit into a message: the query in
  # flight finishes, and the task goes before it starts another.
  defp run_filter_options_load do
    Process.flag(:trap_exit, true)
    result = __MODULE__.load_filter_options()

    receive do
      {:EXIT, _view, _reason} -> exit(:shutdown)
    after
      0 -> result
    end
  end

  @doc false
  def load_filter_options do
    %{workspaces: load_workspaces(), epics: load_epics(), repos: load_repos()}
  end

  # A refresh requested while one is already in flight marks the page stale
  # and gets exactly one more read once the current one lands, so a burst of
  # lifecycle broadcasts costs two reads, not one each (same discipline as
  # BoardLive's `refresh_board/1`, bd-15bn6s).
  defp fetch_tasks(%{assigns: %{tasks_loading?: true}} = socket),
    do: assign(socket, :tasks_stale?, true)

  defp fetch_tasks(socket) do
    f = socket.assigns.f
    page = socket.assigns.page

    socket
    |> assign(:tasks_loading?, true)
    |> assign(:tasks_stale?, false)
    |> start_async(:tasks, fn -> run_tasks_load(f, page) end)
  end

  defp tasks_read_done(socket) do
    socket = assign(socket, :tasks_loading?, false)

    {:noreply, if(socket.assigns.tasks_stale?, do: fetch_tasks(socket), else: socket)}
  end

  defp run_tasks_load(f, page) do
    Process.flag(:trap_exit, true)
    result = __MODULE__.load_tasks(f, page)

    receive do
      {:EXIT, _view, _reason} -> exit(:shutdown)
    after
      0 -> result
    end
  end

  @doc false
  def load_tasks(f, page) do
    # Review engagements are never listed here, under any state tab — they
    # live on /reviews (bd-crk6tb). `/tasks/:id` still resolves them.
    query =
      Issue
      |> Issue.exclude_engagements()
      |> filter_by_state(f.state)
      |> filter_by_query(f.q)
      |> filter_by_workspace(f.workspace)
      |> filter_by_type(f.type)
      |> filter_by_priority(f.priority)
      |> filter_by_difficulty(f.difficulty)
      |> filter_by_repo(f.repo)
      |> filter_by_epic(f.epic)
      |> sort_by(f.sort)

    Paging.paginate(query, page)
  end

  defp load_workspaces, do: Workspace |> Ash.read!() |> Enum.sort_by(& &1.name)

  defp load_epics do
    Issue
    |> Ash.Query.filter(issue_type == :epic)
    |> Ash.read!()
    |> Enum.sort_by(& &1.title)
  end

  # AshSqlite has no `distinct` support (bd-y9civj), so this still uniques in
  # Elixir; the `select` at least keeps every other Issue column off the wire.
  defp load_repos do
    Issue
    |> Issue.exclude_engagements()
    |> Ash.Query.select([:repo])
    |> Ash.read!()
    |> Enum.map(& &1.repo)
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.uniq()
    |> Enum.sort()
  end

  # ---- query filters ----

  defp filter_by_state(query, :all), do: query
  defp filter_by_state(query, :open), do: Ash.Query.filter(query, state != :closed)
  defp filter_by_state(query, state), do: Ash.Query.filter(query, state == ^state)

  defp filter_by_query(query, ""), do: query

  defp filter_by_query(query, q) do
    pattern = "%#{escape_like(q)}%"

    # SQLite's LIKE is case-insensitive for ASCII by default; the ESCAPE
    # clause keeps a literal `%` or `_` typed by the user from acting as a
    # wildcard.
    Ash.Query.filter(
      query,
      fragment("? LIKE ? ESCAPE '\\'", id, ^pattern) or
        fragment("? LIKE ? ESCAPE '\\'", title, ^pattern) or
        fragment("? LIKE ? ESCAPE '\\'", description, ^pattern)
    )
  end

  defp escape_like(q) do
    q
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  defp filter_by_workspace(query, nil), do: query
  defp filter_by_workspace(query, id), do: Ash.Query.filter(query, workspace_id == ^id)

  defp filter_by_type(query, nil), do: query
  defp filter_by_type(query, type), do: Ash.Query.filter(query, issue_type == ^type)

  defp filter_by_priority(query, nil), do: query
  defp filter_by_priority(query, p), do: Ash.Query.filter(query, priority == ^p)

  defp filter_by_difficulty(query, nil), do: query
  defp filter_by_difficulty(query, :none), do: Ash.Query.filter(query, is_nil(difficulty))
  defp filter_by_difficulty(query, d), do: Ash.Query.filter(query, difficulty == ^d)

  defp filter_by_repo(query, nil), do: query
  defp filter_by_repo(query, repo), do: Ash.Query.filter(query, repo == ^repo)

  defp filter_by_epic(query, nil), do: query

  defp filter_by_epic(query, :none) do
    case parented_issue_ids() do
      [] -> query
      parented_ids -> Ash.Query.filter(query, id not in ^parented_ids)
    end
  end

  defp filter_by_epic(query, epic_id) do
    child_ids = children_of(epic_id)
    Ash.Query.filter(query, id in ^child_ids)
  end

  defp parented_issue_ids do
    parent_of = :parent_of

    Dependency
    |> Ash.Query.filter(type == ^parent_of)
    |> Ash.read!()
    |> Enum.map(& &1.to_issue_id)
    |> Enum.uniq()
  end

  defp children_of(epic_id) do
    parent_of = :parent_of

    Dependency
    |> Ash.Query.filter(type == ^parent_of and from_issue_id == ^epic_id)
    |> Ash.read!()
    |> Enum.map(& &1.to_issue_id)
  end

  # Queue order: in-flight work first (`Issue.state_rank`), then P0 before
  # P4, then the most recently touched. All three are SQL sorts, so paging
  # never reorders across a page boundary.
  defp sort_by(query, :status),
    do: Ash.Query.sort(query, state_rank: :asc, priority: :asc, updated_at: :desc)

  defp sort_by(query, :updated), do: Ash.Query.sort(query, updated_at: :desc)
  defp sort_by(query, :created), do: Ash.Query.sort(query, created_at: :desc)
  defp sort_by(query, :priority), do: Ash.Query.sort(query, priority: :asc)
  defp sort_by(query, :difficulty), do: Ash.Query.sort(query, difficulty: :asc_nils_last)

  # ---- URL <-> filter-state ----

  defp parse_filters(params) do
    %{
      state: parse_state(params),
      q: parse_q(params),
      workspace: parse_present_string(params, "workspace"),
      type: parse_type(params),
      priority: parse_priority(params),
      difficulty: parse_difficulty(params),
      repo: parse_present_string(params, "repo"),
      epic: parse_epic(params),
      sort: parse_sort(params)
    }
  end

  defp parse_state(%{"state" => s}) when s in ["open", "all" | @state_values],
    do: String.to_existing_atom(s)

  # The retired "Backlog + Ready" stage select: an old bookmarked
  # `?stage=` still lands on the matching state tab.
  defp parse_state(%{"stage" => "backlog"}), do: :backlog
  defp parse_state(%{"stage" => "ready"}), do: :queued
  defp parse_state(_), do: :open

  defp parse_q(%{"q" => q}) when is_binary(q), do: String.trim(q)
  defp parse_q(_), do: ""

  defp parse_present_string(params, key) do
    case Map.get(params, key) do
      v when is_binary(v) and v != "" -> v
      _ -> nil
    end
  end

  defp parse_type(params) do
    with v when is_binary(v) and v != "" <- Map.get(params, "type"),
         true <- v in Enum.map(@issue_types, &Atom.to_string/1) do
      String.to_existing_atom(v)
    else
      _ -> nil
    end
  end

  defp parse_priority(params) do
    with v when is_binary(v) and v != "" <- Map.get(params, "priority"),
         {n, ""} <- Integer.parse(v),
         true <- n in @priorities do
      n
    else
      _ -> nil
    end
  end

  defp parse_difficulty(%{"difficulty" => "none"}), do: :none

  defp parse_difficulty(params) do
    with v when is_binary(v) and v != "" <- Map.get(params, "difficulty"),
         {n, ""} <- Integer.parse(v),
         true <- n in @difficulties do
      n
    else
      _ -> nil
    end
  end

  defp parse_epic(%{"epic" => "none"}), do: :none
  defp parse_epic(params), do: parse_present_string(params, "epic")

  defp parse_sort(%{"sort" => s}) when s in @sort_values, do: String.to_existing_atom(s)
  defp parse_sort(_), do: :status

  # ---- routes ----

  defp task_path(f, page) do
    %{}
    |> put_param(:state, f.state, @default_filters.state)
    |> put_param(:q, f.q, @default_filters.q)
    |> put_param(:workspace, f.workspace, @default_filters.workspace)
    |> put_param(:type, f.type, @default_filters.type)
    |> put_param(:priority, f.priority, @default_filters.priority)
    |> put_param(:difficulty, f.difficulty, @default_filters.difficulty)
    |> put_param(:repo, f.repo, @default_filters.repo)
    |> put_param(:epic, f.epic, @default_filters.epic)
    |> put_param(:sort, f.sort, @default_filters.sort)
    |> Map.put(:page, page)
    |> then(&~p"/tasks?#{&1}")
  end

  defp put_param(params, _key, default, default), do: params
  defp put_param(params, key, value, _default), do: Map.put(params, key, value)

  # ---- form params / chips ----

  # The filter form's values, as strings — what `to_form/2` and the selects
  # expect. State is not in the form: the tabs own it.
  defp filter_form_params(f) do
    %{
      "q" => f.q,
      "workspace" => f.workspace || "",
      "type" => if(f.type, do: Atom.to_string(f.type), else: ""),
      "priority" => if(f.priority, do: Integer.to_string(f.priority), else: ""),
      "difficulty" => difficulty_select_value(f.difficulty),
      "repo" => f.repo || "",
      "epic" => epic_select_value(f.epic),
      "sort" => Atom.to_string(f.sort)
    }
  end

  defp more_filters_set?(f), do: Enum.any?(@more_filter_keys, &(Map.fetch!(f, &1) != nil))

  defp more_filters_count(f), do: Enum.count(@more_filter_keys, &(Map.fetch!(f, &1) != nil))

  # `[{key, label, value}]` for every filter set away from its default.
  defp active_chips(f, workspaces, epics) do
    for key <- @chip_keys,
        value <- [Map.fetch!(f, key)],
        value != Map.fetch!(@default_filters, key) do
      {key, chip_label(key), chip_value(key, value, workspaces, epics)}
    end
  end

  defp chip_label(:q), do: "search"
  defp chip_label(:epic), do: "parent"
  defp chip_label(key), do: Atom.to_string(key)

  defp chip_value(:q, q, _ws, _epics), do: ~s("#{q}")
  defp chip_value(:workspace, id, ws, _epics), do: workspace_name(ws, id)
  defp chip_value(:type, type, _ws, _epics), do: Phoenix.Naming.humanize(type)
  defp chip_value(:priority, p, _ws, _epics), do: "P#{p}"
  defp chip_value(:difficulty, :none, _ws, _epics), do: "unrated"
  defp chip_value(:difficulty, d, _ws, _epics), do: "D#{d}"
  defp chip_value(:repo, repo, _ws, _epics), do: repo
  defp chip_value(:epic, :none, _ws, _epics), do: "none"

  defp chip_value(:epic, id, _ws, epics) do
    case Enum.find(epics, &(&1.id == id)) do
      %{title: title} -> "#{id} — #{title}"
      _ -> id
    end
  end

  defp workspace_name(workspaces, id) do
    case Enum.find(workspaces, &(&1.id == id)) do
      %{name: name} -> name
      _ -> id
    end
  end

  # The filters with `key` back at its default — what a chip's × links to.
  defp without_filter(f, key), do: Map.put(f, key, Map.fetch!(@default_filters, key))

  # Every chip cleared; the state tab and sort stay where they are.
  defp without_filters(f), do: Enum.reduce(@chip_keys, f, &without_filter(&2, &1))

  defp state_label(:open), do: "open"
  defp state_label(:all), do: nil
  defp state_label(state), do: Atom.to_string(state)

  # ---- render ----

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :chips, active_chips(assigns.f, assigns.workspaces, assigns.epics))

    ~H"""
    <Layouts.app
      flash={@flash}
      banner_rev={@banner_rev}
      current_path={@current_path}
      quotas={@quotas}
      quota_on_exhaustion={@quota_on_exhaustion}
      open_epic_count={@open_epic_count}
      live={@live}
      coordinator_inbox={@coordinator_inbox}
      coordinator_outstanding_count={@coordinator_outstanding_count}
      coordinator_inbox_now={@coordinator_inbox_now}
    >
      <div class="p-4 sm:p-6 max-w-7xl mx-auto space-y-6">
        <WardmastWeb.CoreComponents.Domain.index_header
          icon="hero-clipboard-document-list"
          title={cap_plural(@issue_label)}
          count={@total_count}
          subtitle={"Every #{@issue_label}, filterable and paged. The dashboard shows only the current ones."}
        >
          <:actions>
            <WardmastWeb.CoreComponents.Feedback.live_badge live={@live} />
            <WardmastWeb.CoreComponents.Core.button
              type="button"
              variant="primary"
              size="sm"
              phx-click={JS.navigate(~p"/tasks/new")}
            >
              <:icon><WardmastWeb.CoreComponents.Core.icon name="hero-plus" size={13} /></:icon>
              New {@issue_label}
            </WardmastWeb.CoreComponents.Core.button>
          </:actions>
        </WardmastWeb.CoreComponents.Domain.index_header>

        <WardmastWeb.CoreComponents.Navigation.filter_tabs
          id="tasks-state-tabs"
          tabs={@filter_tabs}
          active={Atom.to_string(@f.state)}
          tab_path={fn value -> task_path(%{@f | state: String.to_existing_atom(value)}, 1) end}
        />

        <.form
          for={@form}
          id="tasks-filter-form"
          phx-change="filter"
          phx-submit="filter"
          class="flex flex-col gap-2.5 p-3 rounded-[var(--radius-field)] border border-solid border-[var(--border-strong)] bg-[var(--arb-canvas-sunken)]"
        >
          <div class="flex flex-col sm:flex-row sm:items-center gap-2.5">
            <div class="flex-1 min-w-0">
              <WardmastWeb.CoreComponents.Forms.input
                type="search"
                name={@form[:q].name}
                id="tasks-search"
                value={@form[:q].value}
                placeholder={"Search #{plural(@issue_label)} by id, title or description…"}
                aria-label={"Search #{plural(@issue_label)}"}
                autocomplete="off"
                phx-debounce="300"
                mono={false}
                icon={search_icon(%{})}
              />
            </div>
            <label for="tasks-filter-sort" class="flex items-center gap-2 shrink-0">
              <span class="text-[11px] font-medium text-[var(--text-label)] whitespace-nowrap">
                Sort by
              </span>
              <div class="flex-1 min-w-0 sm:flex-none sm:w-[150px]">
                <WardmastWeb.CoreComponents.Forms.select
                  name={@form[:sort].name}
                  id="tasks-filter-sort"
                  size="sm"
                  value={@form[:sort].value}
                  options={@sort_options}
                />
              </div>
            </label>
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <div class={filter_slot_class()}>
              <WardmastWeb.CoreComponents.Forms.select
                name={@form[:workspace].name}
                id="tasks-filter-workspace"
                size="sm"
                prompt="Any workspace"
                aria-label="Workspace"
                value={@form[:workspace].value}
                options={
                  ensure_selected_option(Enum.map(@workspaces, &{&1.name, &1.id}), @f.workspace)
                }
              />
            </div>
            <div class={filter_slot_class()}>
              <WardmastWeb.CoreComponents.Forms.select
                name={@form[:type].name}
                id="tasks-filter-type"
                size="sm"
                prompt="Any type"
                aria-label="Type"
                value={@form[:type].value}
                options={Enum.map(@issue_types, &{Phoenix.Naming.humanize(&1), Atom.to_string(&1)})}
              />
            </div>
            <div class={filter_slot_class()}>
              <WardmastWeb.CoreComponents.Forms.select
                name={@form[:priority].name}
                id="tasks-filter-priority"
                size="sm"
                prompt="Any priority"
                aria-label="Priority"
                value={@form[:priority].value}
                options={Enum.map(@priorities, &{"P#{&1}", Integer.to_string(&1)})}
              />
            </div>
            <button
              type="button"
              id="tasks-more-filters-toggle"
              phx-click="toggle_more_filters"
              aria-expanded={to_string(@more_filters_open?)}
              aria-controls="tasks-more-filters"
              class={[
                "inline-flex items-center gap-1.5 h-[var(--control-sm)] px-2.5 rounded-[var(--radius-field)] cursor-pointer",
                "border border-dashed border-[var(--border-strong)] bg-transparent",
                "text-[11.5px] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:border-[var(--accent-primary)]",
                "transition-colors duration-[var(--dur-hover)]"
              ]}
            >
              <WardmastWeb.CoreComponents.Core.icon
                name="hero-adjustments-horizontal-micro"
                size={12}
              />
              <span>{if @more_filters_open?, do: "Fewer filters", else: "More filters"}</span>
              <span
                :if={more_filters_count(@f) > 0}
                id="tasks-more-filters-count"
                class="inline-flex items-center justify-center min-w-[16px] h-[16px] px-1 rounded-full bg-[var(--accent-primary)] text-[10px] font-semibold text-[var(--surface-card)]"
              >
                {more_filters_count(@f)}
              </span>
              <WardmastWeb.CoreComponents.Core.icon
                name="hero-chevron-down-micro"
                size={11}
                class={["transition-transform", @more_filters_open? && "rotate-180"]}
              />
            </button>
          </div>

          <div
            id="tasks-more-filters"
            data-open={to_string(@more_filters_open?)}
            class={["flex flex-wrap items-center gap-2", !@more_filters_open? && "hidden"]}
          >
            <div class={filter_slot_class()}>
              <WardmastWeb.CoreComponents.Forms.select
                name={@form[:difficulty].name}
                id="tasks-filter-difficulty"
                size="sm"
                prompt="Any difficulty"
                aria-label="Difficulty"
                value={@form[:difficulty].value}
                options={[
                  {"Unrated", "none"} | Enum.map(@difficulties, &{"D#{&1}", Integer.to_string(&1)})
                ]}
              />
            </div>
            <div class={filter_slot_class()}>
              <WardmastWeb.CoreComponents.Forms.select
                name={@form[:repo].name}
                id="tasks-filter-repo"
                size="sm"
                prompt="Any repo"
                aria-label="Repo"
                value={@form[:repo].value}
                options={ensure_selected_option(@repos, @f.repo)}
              />
            </div>
            <div class={[filter_slot_class(), "sm:w-[260px]"]}>
              <WardmastWeb.CoreComponents.Forms.select
                name={@form[:epic].name}
                id="tasks-filter-epic"
                size="sm"
                prompt="Any parent"
                aria-label="Parent epic"
                value={@form[:epic].value}
                options={
                  ensure_selected_option(
                    [{"No parent", "none"} | Enum.map(@epics, &{"#{&1.id} — #{&1.title}", &1.id})],
                    epic_extra_selected(@f.epic)
                  )
                }
              />
            </div>
          </div>

          <div
            :if={@chips != []}
            id="tasks-active-filters"
            class="flex flex-wrap items-center gap-1.5 pt-2.5 border-t border-dashed border-[var(--border-strong)]"
          >
            <span class="mr-0.5 text-[11px] text-[var(--text-label)]">Filtered by</span>
            <.link
              :for={{key, label, value} <- @chips}
              id={"tasks-chip-#{key}"}
              patch={task_path(without_filter(@f, key), 1)}
              aria-label={"Remove #{label} filter"}
              title={"Remove #{label} filter"}
              class={[
                "group inline-flex items-center gap-1 max-w-full h-[22px] pl-2 pr-1 rounded-full",
                "border border-solid border-[var(--border-strong)] bg-[var(--surface-card)]",
                "font-[family-name:var(--font-mono)] text-[11px]",
                "hover:border-[var(--accent-primary)] transition-colors duration-[var(--dur-hover)]"
              ]}
            >
              <span class="text-[var(--text-label)]">{label}:</span>
              <span class="truncate max-w-[220px] text-[var(--text-title)]">{value}</span>
              <WardmastWeb.CoreComponents.Core.icon
                name="hero-x-mark-micro"
                size={12}
                class="shrink-0 opacity-60 group-hover:opacity-100"
              />
            </.link>
            <.link
              id="tasks-clear-filters"
              patch={task_path(without_filters(@f), 1)}
              class="ml-1 text-[11.5px] text-[var(--text-link)] hover:underline whitespace-nowrap"
            >
              Clear all
            </.link>
          </div>
        </.form>

        <div
          :if={@filter_options_error}
          id="tasks-filter-options-error"
          role="alert"
          class="flex items-start gap-2 px-3 py-2.5 rounded-[var(--radius-field)] border border-solid border-[var(--arb-fail-edge)] bg-[var(--arb-fail-wash)] text-[12px] text-[var(--arb-fail-text)]"
        >
          <WardmastWeb.CoreComponents.Core.icon
            name="hero-exclamation-triangle-micro"
            class="size-4 shrink-0 mt-px"
          />
          <span class="grow min-w-0 break-words">
            Could not load filter options: {@filter_options_error}
          </span>
          <button
            type="button"
            id="tasks-filter-options-retry"
            phx-click="retry_filter_options"
            class={[
              "shrink-0 px-2 h-[22px] rounded-[var(--radius-field)] cursor-pointer",
              "border border-solid border-[var(--arb-fail-edge)] bg-[var(--surface-chrome)]",
              "text-[11px] text-[var(--text-secondary)] hover:text-[var(--text-primary)] transition-colors"
            ]}
          >
            Retry
          </button>
        </div>

        <div
          id="tasks-panel"
          data-state={tasks_state(@tasks_loaded?, @tasks_error)}
          aria-busy={to_string(not @tasks_loaded? and is_nil(@tasks_error))}
        >
          <WardmastWeb.CoreComponents.Core.panel body_class="flex flex-col gap-4">
            <div
              :if={@tasks_error}
              id="tasks-error"
              role="alert"
              class="flex items-start gap-2 px-3 py-2.5 rounded-[var(--radius-field)] border border-solid border-[var(--arb-fail-edge)] bg-[var(--arb-fail-wash)] text-[12px] text-[var(--arb-fail-text)]"
            >
              <WardmastWeb.CoreComponents.Core.icon
                name="hero-exclamation-triangle-micro"
                class="size-4 shrink-0 mt-px"
              />
              <span class="grow min-w-0 break-words">
                Could not load {plural(@issue_label)}: {@tasks_error}<span :if={@tasks_loaded?}> — showing the last page that loaded.</span>
              </span>
              <button
                type="button"
                id="tasks-retry"
                phx-click="retry_tasks"
                class={[
                  "shrink-0 px-2 h-[22px] rounded-[var(--radius-field)] cursor-pointer",
                  "border border-solid border-[var(--arb-fail-edge)] bg-[var(--surface-chrome)]",
                  "text-[11px] text-[var(--text-secondary)] hover:text-[var(--text-primary)] transition-colors"
                ]}
              >
                Retry
              </button>
            </div>

            <div
              :if={not @tasks_loaded? and is_nil(@tasks_error)}
              id="tasks-loading"
              aria-label={"Loading #{plural(@issue_label)}"}
              class="flex flex-col gap-1.5"
            >
              <div
                :for={n <- 1..5}
                id={"tasks-loading-#{n}"}
                aria-hidden="true"
                class="h-[34px] rounded-[var(--radius-field)] border border-solid border-[var(--border-strong)] bg-[var(--surface-card)] animate-pulse"
              >
              </div>
            </div>

            <div :if={@tasks_loaded? and @tasks == []} id="tasks-empty">
              <WardmastWeb.CoreComponents.Feedback.empty_state icon="hero-clipboard-document-list">
                {empty_message(@f.state, @chips, @issue_label)}
                <.link
                  :if={@chips != []}
                  id="tasks-empty-clear-filters"
                  patch={task_path(without_filters(@f), 1)}
                  class="text-[var(--text-link)] hover:underline"
                >
                  Clear filters
                </.link>
              </WardmastWeb.CoreComponents.Feedback.empty_state>
            </div>

            <ul :if={@tasks_loaded? and @tasks != []} id="tasks" class="flex flex-col gap-1.5">
              <li :for={b <- @tasks} class={issue_row_class(b)}>
                <.priority_tag priority={b.priority} />
                <.difficulty_meter difficulty={b.difficulty} />
                <.link
                  navigate={~p"/tasks/#{b.id}"}
                  class="min-w-0 flex-1 flex items-center gap-2 group"
                >
                  <span class="font-[family-name:var(--font-mono)] text-[10.5px] text-[var(--text-secondary)] shrink-0 group-hover:text-[var(--text-link)] transition-colors">
                    {b.id}
                  </span>
                  <span
                    class="truncate text-[12.5px] font-medium text-[var(--text-title)] group-hover:text-[var(--text-link)] transition-colors"
                    title={b.title}
                  >
                    {b.title}
                  </span>
                </.link>
                <WardmastWeb.CoreComponents.Core.copy_id id={b.id} />
                <.status_chip status={b.state} />
              </li>
            </ul>

            <WardmastWeb.CoreComponents.Navigation.pager
              :if={@tasks_loaded?}
              page={@page}
              total_pages={@total_pages}
              total_count={@total_count}
              page_path={fn page -> task_path(@f, page) end}
              class={@tasks != [] && "pt-2"}
            />
          </WardmastWeb.CoreComponents.Core.panel>
        </div>

        <WardmastWeb.CoreComponents.Navigation.back_link />
      </div>
    </Layouts.app>
    """
  end

  # ---- view helpers ----

  defp search_icon(assigns) do
    ~H"""
    <WardmastWeb.CoreComponents.Core.icon
      name="hero-magnifying-glass-micro"
      size={13}
      color="var(--text-label)"
    />
    """
  end

  # Compact, wrapping filter controls: two to a row at phone width, a fixed
  # width from `sm` up.
  defp filter_slot_class, do: "min-w-[130px] flex-1 sm:flex-none sm:w-[170px]"

  defp empty_message(state, [], label) do
    "No #{[state_label(state), plural(label)] |> Enum.reject(&is_nil/1) |> Enum.join(" ")} yet."
  end

  defp empty_message(state, chips, label) do
    filters = Enum.map_join(chips, ", ", fn {_key, name, value} -> "#{name}: #{value}" end)
    noun = [state_label(state), plural(label)] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
    "No #{noun} match the active filters (#{filters})."
  end

  defp tasks_state(_loaded?, error) when not is_nil(error), do: "error"
  defp tasks_state(true, nil), do: "loaded"
  defp tasks_state(false, nil), do: "loading"

  defp difficulty_select_value(:none), do: "none"
  defp difficulty_select_value(d) when is_integer(d), do: Integer.to_string(d)
  defp difficulty_select_value(nil), do: ""

  defp epic_select_value(:none), do: "none"
  defp epic_select_value(id) when is_binary(id), do: id
  defp epic_select_value(nil), do: ""

  defp epic_extra_selected(id) when is_binary(id), do: id
  defp epic_extra_selected(_), do: nil

  # The workspace/repo/epic filter lists load async and can be `[]` while
  # loading, or stay `[]` after a failed load. If the URL already names a
  # value not yet in the list, the select's browser-rendered value would
  # silently fall back to the prompt option — and the next unrelated
  # `phx-change` would then push_patch that filter away (bd-y9civj).
  # Keeping the current value as an option (even without its real label)
  # until the real list lands avoids losing it.
  defp ensure_selected_option(options, nil), do: options

  defp ensure_selected_option(options, selected) do
    if Enum.any?(options, &(option_value(&1) == selected)) do
      options
    else
      options ++ [{selected, selected}]
    end
  end

  defp option_value({_label, value}), do: value
  defp option_value(value), do: value

  # P1 is the only priority that owns the row: a red left rule plus a faint
  # wash, matching the accent-rule treatment `Domain.task_card/1` uses for
  # its `fail` accent. Closed issues recede instead — opacity 0.62, no rule.
  defp issue_row_class(issue) do
    [
      "flex items-center gap-2 px-3 py-2 rounded-[var(--radius-field)] border border-solid",
      "border-[var(--border-strong)] hover:bg-[var(--arb-raised-hover)]",
      "transition-colors duration-[var(--dur-hover)]",
      if(issue.priority == 1,
        do: [
          "bg-[var(--arb-fail-wash)]",
          "border-l-[length:var(--border-accent-width)] border-l-[color:var(--arb-fail)]"
        ],
        else: "bg-[var(--surface-card)]"
      ),
      issue.state == :closed && "opacity-[0.62]"
    ]
  end
end
