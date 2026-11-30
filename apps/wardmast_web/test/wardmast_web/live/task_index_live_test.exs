defmodule WardmastWeb.TaskIndexLiveTest do
  use WardmastWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Wardmast.LifecycleFixtures

  alias Wardmast.Tasks.{Issue, Workspace}

  # Both the filter-option lists and the result page arrive by
  # `start_async/3` after the connected mount (bd-y9civj); everything but the
  # async tests themselves wants the page once it has landed.
  @async_timeout WardmastWeb.Test.Timing.scale(5_000)

  defp live_tasks(conn, path) do
    {:ok, view, _html} = live(conn, path)
    {:ok, view, render_async(view, @async_timeout)}
  end

  setup do
    {:ok, ws} =
      Ash.create(Workspace, %{name: "bi-#{System.unique_integer([:positive])}", prefix: "bix"})

    {:ok, ws: ws}
  end

  describe "default view" do
    test "hides closed tickets and selects the Open tab", %{conn: conn, ws: ws} do
      {:ok, open} = Ash.create(Issue, %{title: "open-directive", workspace_id: ws.id})
      {:ok, to_close} = Ash.create(Issue, %{title: "closed-directive", workspace_id: ws.id})
      {:ok, closed} = Ash.update(to_close, %{}, action: :close)
      active = ws |> new_issue("active-directive") |> put_state!(:active)
      verifying = ws |> new_issue("verifying-directive") |> put_state!(:verifying)

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")

      assert has_element?(view, ~s(#tasks a[href="/tasks/#{open.id}"]))
      assert has_element?(view, ~s(#tasks a[href="/tasks/#{active.id}"]))
      assert has_element?(view, ~s(#tasks a[href="/tasks/#{verifying.id}"]))
      refute has_element?(view, ~s(#tasks a[href="/tasks/#{closed.id}"]))
      assert has_element?(view, ~s(#tasks-state-tabs a[aria-current="page"]), "Open")
    end

    test "the All tab lists every directive, closed included", %{conn: conn, ws: ws} do
      {:ok, open} = Ash.create(Issue, %{title: "open-directive", workspace_id: ws.id})
      {:ok, to_close} = Ash.create(Issue, %{title: "closed-directive", workspace_id: ws.id})
      {:ok, closed} = Ash.update(to_close, %{}, action: :close)

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks?#{%{state: :all}}")

      assert has_element?(view, ~s(#tasks a[href="/tasks/#{open.id}"]))
      assert has_element?(view, ~s(#tasks a[href="/tasks/#{closed.id}"]))
      assert has_element?(view, ~s(#tasks-state-tabs a[aria-current="page"]), "All")
    end

    test "Closed is one click away from the default view", %{conn: conn, ws: ws} do
      {:ok, to_close} = Ash.create(Issue, %{title: "closed-directive", workspace_id: ws.id})
      {:ok, closed} = Ash.update(to_close, %{}, action: :close)

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")
      refute has_element?(view, ~s(#tasks a[href="/tasks/#{closed.id}"]))

      view |> element("#tasks-state-tabs a", "Closed") |> render_click()
      assert_patch(view, ~p"/tasks?#{%{page: 1, state: :closed}}")
      render_async(view, @async_timeout)

      assert has_element?(view, ~s(#tasks a[href="/tasks/#{closed.id}"]))
    end
  end

  defp new_issue(ws, title, attrs \\ %{}) do
    {:ok, issue} = Ash.create(Issue, Map.merge(%{title: title, workspace_id: ws.id}, attrs))
    issue
  end

  describe "review engagements (bd-crk6tb)" do
    # An engagement is `review_only == true and not is_nil(source_pr)`; it lives
    # on /reviews, never in the list. The two half-matches are ordinary work.
    defp engagement_fixtures(ws) do
      {:ok, eng} =
        Ash.create(Issue, %{
          title: "Review engagement: 7",
          tracker_type: :none,
          review_only: true,
          source_pr: "7",
          workspace_id: ws.id
        })

      {:ok, worker_review} =
        Ash.create(Issue, %{title: "worker-review-task", review_only: true, workspace_id: ws.id})

      {:ok, follow_up} =
        Ash.create(Issue, %{
          title: "prpatrol-follow-up",
          tracker_type: :none,
          source_pr: "8",
          workspace_id: ws.id
        })

      {eng, worker_review, follow_up}
    end

    test "an engagement is hidden under every state tab, including All", %{conn: conn, ws: ws} do
      {eng, _wr, _fu} = engagement_fixtures(ws)
      {:ok, _} = Ash.update(eng, %{}, action: :close)
      {eng2, _wr, _fu} = engagement_fixtures(ws)

      for path <- [
            ~p"/tasks",
            ~p"/tasks?#{%{state: :all}}",
            ~p"/tasks?#{%{state: :closed}}",
            ~p"/tasks?#{%{state: :backlog}}",
            ~p"/tasks?#{%{state: :active}}"
          ] do
        {:ok, view, _html} = live_tasks(conn, path)
        refute has_element?(view, ~s(a[href="/tasks/#{eng.id}"])), path
        refute has_element?(view, ~s(a[href="/tasks/#{eng2.id}"])), path
      end
    end

    test "a worker_review task and a PRPatrol follow-up still appear", %{conn: conn, ws: ws} do
      {_eng, worker_review, follow_up} = engagement_fixtures(ws)

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")

      assert has_element?(view, ~s(a[href="/tasks/#{worker_review.id}"]))
      assert has_element?(view, ~s(a[href="/tasks/#{follow_up.id}"]))
    end

    test "an engagement's own detail page still renders", %{conn: conn, ws: ws} do
      {eng, _wr, _fu} = engagement_fixtures(ws)

      {:ok, view, _html} = live(conn, ~p"/tasks/#{eng.id}")
      html = render_async(view, @async_timeout)
      assert html =~ "Review engagement: 7"
    end
  end

  test "the closed filter narrows to closed directives only", %{conn: conn, ws: ws} do
    {:ok, _open} = Ash.create(Issue, %{title: "still-open", workspace_id: ws.id})
    {:ok, to_close} = Ash.create(Issue, %{title: "now-closed", workspace_id: ws.id})
    {:ok, _} = Ash.update(to_close, %{}, action: :close)

    {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{state: :closed}}")

    assert html =~ "now-closed"
    refute html =~ "still-open"
  end

  test "empty filter renders the empty state", %{conn: conn} do
    {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{state: :active}}")
    assert html =~ ~s(id="tasks-empty")
  end

  test "a row links to the task detail page", %{conn: conn, ws: ws} do
    {:ok, task} = Ash.create(Issue, %{title: "linkable", workspace_id: ws.id})

    {:ok, _view, html} = live_tasks(conn, ~p"/tasks")
    assert html =~ ~s(href="/tasks/#{task.id}")
  end

  test "live: a newly created directive appears via PubSub", %{conn: conn, ws: ws} do
    {:ok, view, html} = live_tasks(conn, ~p"/tasks")
    refute html =~ "freshly-minted"

    {:ok, _b} = Ash.create(Issue, %{title: "freshly-minted", workspace_id: ws.id})
    :sys.get_state(view.pid)

    assert render_async(view, @async_timeout) =~ "freshly-minted"
  end

  describe "row anatomy and design" do
    test "a P1 issue row carries the red tint and left rule", %{conn: conn, ws: ws} do
      {:ok, p1} =
        Ash.create(Issue, %{title: "urgent-fix", workspace_id: ws.id, priority: 1})

      {:ok, p2} = Ash.create(Issue, %{title: "normal-fix", workspace_id: ws.id, priority: 2})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks")

      p1_row = row_html(html, p1.id)
      p2_row = row_html(html, p2.id)

      assert p1_row =~ "bg-[var(--arb-fail-wash)]"
      refute p1_row =~ "bg-[var(--surface-card)]"
      assert p1_row =~ "arb-fail"
      refute p2_row =~ "arb-fail"
    end

    test "a closed issue row is rendered at reduced opacity", %{conn: conn, ws: ws} do
      {:ok, task} = Ash.create(Issue, %{title: "wraps-up", workspace_id: ws.id})
      {:ok, task} = Ash.update(task, %{}, action: :close)

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{state: :closed}}")

      assert row_html(html, task.id) =~ "opacity-[0.62]"
    end

    test "a row shows the priority tag, difficulty meter, id, title, and state chip",
         %{conn: conn, ws: ws} do
      {:ok, task} =
        Ash.create(Issue, %{
          title: "full-anatomy",
          workspace_id: ws.id,
          priority: 3,
          difficulty: 2
        })

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks")
      row = row_html(html, task.id)

      assert row =~ "P3"
      assert row =~ "Difficulty D2"
      assert row =~ task.id
      assert row =~ "full-anatomy"
      assert row =~ "backlog"
    end

    defp row_html(html, id) do
      link = ~s(href="/tasks/#{id}")
      link_pos = :binary.match(html, link) |> elem(0)

      li_start =
        :binary.matches(html, "<li ")
        |> Enum.map(&elem(&1, 0))
        |> Enum.filter(&(&1 < link_pos))
        |> List.last()

      li_end =
        :binary.match(html, "</li>", scope: {link_pos, byte_size(html) - link_pos}) |> elem(0)

      binary_part(html, li_start, li_end - li_start)
    end
  end

  describe "filter tabs" do
    test "Open, one tab per lifecycle state, then All, linking the literal state value",
         %{conn: conn} do
      {:ok, view, html} = live_tasks(conn, ~p"/tasks")

      labels =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query("#tasks-state-tabs a")
        |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

      assert labels == ~w(Open Backlog Queued Active Merging Verifying Closed All)

      # Open is the default, so its link carries no state param; All does.
      assert has_element?(view, ~s(#tasks-state-tabs a[href="/tasks?page=1"]), "Open")
      assert html =~ ~r/href="\/tasks\?[^"]*state=all/

      for {label, state} <- [
            {"Backlog", "backlog"},
            {"Queued", "queued"},
            {"Active", "active"},
            {"Merging", "merging"},
            {"Verifying", "verifying"},
            {"Closed", "closed"}
          ] do
        assert html =~ label
        assert html =~ ~r/href="\/tasks\?[^"]*state=#{state}/
      end

      refute html =~ ~r/href="\/tasks\?[^"]*status=/
    end
  end

  describe "create" do
    test "the New button links to the standalone /tasks/new create screen",
         %{conn: conn} do
      {:ok, _view, html} = live_tasks(conn, ~p"/tasks")

      assert html =~ "/tasks/new"

      {:ok, _new_view, new_html} = live(conn, ~p"/tasks/new")
      assert new_html =~ "Create a ticket"
    end
  end

  describe "text search" do
    test "an id substring hits, case-insensitively", %{conn: conn, ws: ws} do
      {:ok, task} = Ash.create(Issue, %{title: "unrelated title", workspace_id: ws.id})
      {:ok, _other} = Ash.create(Issue, %{title: "noise", workspace_id: ws.id})

      substring = task.id |> String.slice(4, 3) |> String.upcase()

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{q: substring}}")

      assert html =~ task.id
      refute html =~ "noise"
    end

    test "a title substring hits, case-insensitively", %{conn: conn, ws: ws} do
      {:ok, task} = Ash.create(Issue, %{title: "Frobnicate the Widget", workspace_id: ws.id})
      {:ok, _other} = Ash.create(Issue, %{title: "totally different", workspace_id: ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{q: "widget"}}")

      assert html =~ task.id
      refute html =~ "totally different"
    end

    test "a query with no matches renders the empty state naming the search",
         %{conn: conn, ws: ws} do
      {:ok, _task} = Ash.create(Issue, %{title: "present", workspace_id: ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{q: "zzz-nope-zzz"}}")

      assert html =~ ~s(id="tasks-empty")
      assert html =~ "zzz-nope-zzz"
    end

    test "search paginates correctly across many matches", %{conn: conn, ws: ws} do
      for n <- 1..30 do
        {:ok, _} = Ash.create(Issue, %{title: "match-#{n}", workspace_id: ws.id})
      end

      {:ok, _} = Ash.create(Issue, %{title: "no-hit-here", workspace_id: ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{q: "match-"}}")

      assert html =~ "30 total"
      assert html =~ "1 / 2"
      refute html =~ "no-hit-here"
    end

    test "a literal % in the search term is not treated as a wildcard", %{conn: conn, ws: ws} do
      {:ok, task} = Ash.create(Issue, %{title: "100% done", workspace_id: ws.id})
      {:ok, _other} = Ash.create(Issue, %{title: "unrelated title", workspace_id: ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{q: "100%"}}")

      assert html =~ task.id
      refute html =~ "unrelated title"
    end
  end

  describe "filters" do
    test "state filter includes verifying", %{conn: conn, ws: ws} do
      {:ok, task} = Ash.create(Issue, %{title: "parked-for-verification", workspace_id: ws.id})
      # bd-842qio: only work in progress parks for verification.
      task = put_state!(task, :verifying)
      {:ok, _open} = Ash.create(Issue, %{title: "still-open", workspace_id: ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{state: :verifying}}")

      assert html =~ task.id
      refute html =~ "still-open"
    end

    test "workspace filter narrows to one workspace", %{conn: conn, ws: ws} do
      {:ok, other_ws} =
        Ash.create(Workspace, %{
          name: "other-#{System.unique_integer([:positive])}",
          prefix: "oth"
        })

      {:ok, task} = Ash.create(Issue, %{title: "in-target-ws", workspace_id: ws.id})
      {:ok, _other} = Ash.create(Issue, %{title: "in-other-ws", workspace_id: other_ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{workspace: ws.id}}")

      assert html =~ task.id
      refute html =~ "in-other-ws"
    end

    test "type filter narrows to one issue_type", %{conn: conn, ws: ws} do
      {:ok, bug} =
        Ash.create(Issue, %{title: "a-bug", workspace_id: ws.id, issue_type: :bug})

      {:ok, _chore} =
        Ash.create(Issue, %{title: "a-chore", workspace_id: ws.id, issue_type: :chore})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{type: :bug}}")

      assert html =~ bug.id
      refute html =~ "a-chore"
    end

    test "priority filter narrows to one priority", %{conn: conn, ws: ws} do
      {:ok, p0} = Ash.create(Issue, %{title: "top-priority", workspace_id: ws.id, priority: 0})
      {:ok, _p3} = Ash.create(Issue, %{title: "low-priority", workspace_id: ws.id, priority: 3})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{priority: 0}}")

      assert html =~ p0.id
      refute html =~ "low-priority"
    end

    test "difficulty filter narrows to one difficulty", %{conn: conn, ws: ws} do
      {:ok, d3} = Ash.create(Issue, %{title: "d3-task", workspace_id: ws.id, difficulty: 3})
      {:ok, _d1} = Ash.create(Issue, %{title: "d1-task", workspace_id: ws.id, difficulty: 1})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{difficulty: 3}}")

      assert html =~ d3.id
      refute html =~ "d1-task"
    end

    test "difficulty filter's 'unrated' option matches nil difficulty", %{conn: conn, ws: ws} do
      {:ok, unrated} = Ash.create(Issue, %{title: "no-difficulty", workspace_id: ws.id})

      {:ok, _rated} =
        Ash.create(Issue, %{title: "has-difficulty", workspace_id: ws.id, difficulty: 2})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{difficulty: "none"}}")

      assert html =~ unrated.id
      refute html =~ "has-difficulty"
    end

    test "a legacy ?stage=backlog URL lands on the Backlog tab", %{conn: conn, ws: ws} do
      {:ok, backlog} =
        Ash.create(Issue, %{title: "in-backlog", workspace_id: ws.id, issue_type: :task})

      {:ok, ready} =
        Ash.create(Issue, %{title: "in-ready", workspace_id: ws.id, issue_type: :task})

      {:ok, _ready} = Ash.update(ready, %{}, action: :promote_to_ready)

      {:ok, view, html} = live_tasks(conn, ~p"/tasks?#{%{stage: :backlog}}")

      assert html =~ backlog.id
      refute html =~ "in-ready"
      assert has_element?(view, ~s(#tasks-state-tabs a[aria-current="page"]), "Backlog")
    end

    test "a legacy ?stage=ready URL lands on the Queued tab", %{conn: conn, ws: ws} do
      {:ok, _backlog} =
        Ash.create(Issue, %{title: "in-backlog", workspace_id: ws.id, issue_type: :task})

      {:ok, ready} =
        Ash.create(Issue, %{title: "in-ready", workspace_id: ws.id, issue_type: :task})

      {:ok, ready} = Ash.update(ready, %{}, action: :promote_to_ready)

      {:ok, view, html} = live_tasks(conn, ~p"/tasks?#{%{stage: :ready}}")

      assert html =~ ready.id
      refute html =~ "in-backlog"
      assert has_element?(view, ~s(#tasks-state-tabs a[aria-current="page"]), "Queued")
    end

    test "repo filter narrows to one repo", %{conn: conn, ws: ws} do
      {:ok, task} =
        Ash.create(Issue, %{title: "in-tonic", workspace_id: ws.id, repo: "org/tonic"})

      {:ok, _other} =
        Ash.create(Issue, %{title: "in-apex", workspace_id: ws.id, repo: "org/apex"})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{repo: "org/tonic"}}")

      assert html =~ task.id
      refute html =~ "in-apex"
    end

    test "parent-epic filter narrows to an epic's children", %{conn: conn, ws: ws} do
      {:ok, epic} =
        Ash.create(Issue, %{title: "the-epic", workspace_id: ws.id, issue_type: :epic})

      {:ok, other_epic} =
        Ash.create(Issue, %{title: "another-epic", workspace_id: ws.id, issue_type: :epic})

      {:ok, child} = Ash.create(Issue, %{title: "epic-child", workspace_id: ws.id})
      {:ok, other_child} = Ash.create(Issue, %{title: "other-epic-child", workspace_id: ws.id})

      {:ok, _dep} =
        Ash.create(Wardmast.Tasks.Dependency, %{
          from_issue_id: epic.id,
          to_issue_id: child.id,
          type: :parent_of
        })

      {:ok, _dep2} =
        Ash.create(Wardmast.Tasks.Dependency, %{
          from_issue_id: other_epic.id,
          to_issue_id: other_child.id,
          type: :parent_of
        })

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{epic: epic.id}}")

      assert html =~ child.id
      refute html =~ "other-epic-child"
    end

    test "parent-epic filter's 'no parent' option excludes parented issues",
         %{conn: conn, ws: ws} do
      {:ok, epic} =
        Ash.create(Issue, %{title: "the-epic", workspace_id: ws.id, issue_type: :epic})

      {:ok, child} = Ash.create(Issue, %{title: "has-a-parent", workspace_id: ws.id})
      {:ok, orphan} = Ash.create(Issue, %{title: "no-parent-here", workspace_id: ws.id})

      {:ok, _dep} =
        Ash.create(Wardmast.Tasks.Dependency, %{
          from_issue_id: epic.id,
          to_issue_id: child.id,
          type: :parent_of
        })

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{epic: "none"}}")

      assert html =~ orphan.id
      refute html =~ "has-a-parent"
    end

    test "parent-epic filter's 'no parent' option shows everything when no dependency rows exist at all",
         %{conn: conn, ws: ws} do
      {:ok, orphan} = Ash.create(Issue, %{title: "only-orphan-around", workspace_id: ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{epic: "none"}}")

      assert html =~ orphan.id
    end

    test "a three-way filter combination (state + type + priority) is AND'd",
         %{conn: conn, ws: ws} do
      {:ok, target} =
        Ash.create(Issue, %{
          title: "matches-all-three",
          workspace_id: ws.id,
          issue_type: :bug,
          priority: 1
        })

      {:ok, _wrong_type} =
        Ash.create(Issue, %{
          title: "wrong-type",
          workspace_id: ws.id,
          issue_type: :chore,
          priority: 1
        })

      {:ok, _wrong_priority} =
        Ash.create(Issue, %{
          title: "wrong-priority",
          workspace_id: ws.id,
          issue_type: :bug,
          priority: 3
        })

      {:ok, wrong_state} =
        Ash.create(Issue, %{
          title: "wrong-state",
          workspace_id: ws.id,
          issue_type: :bug,
          priority: 1
        })

      {:ok, _} = Ash.update(wrong_state, %{}, action: :close)

      {:ok, _view, html} =
        live_tasks(conn, ~p"/tasks?#{%{state: :backlog, type: :bug, priority: 1}}")

      assert html =~ target.id
      refute html =~ "wrong-type"
      refute html =~ "wrong-priority"
      refute html =~ "wrong-state"
    end
  end

  describe "sorting" do
    test "sort=priority orders P0 before P4", %{conn: conn, ws: ws} do
      {:ok, low} = Ash.create(Issue, %{title: "low-pri", workspace_id: ws.id, priority: 4})
      {:ok, high} = Ash.create(Issue, %{title: "high-pri", workspace_id: ws.id, priority: 0})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{sort: :priority}}")

      assert String.contains?(html, high.id) and String.contains?(html, low.id)
      assert index_of(html, high.id) < index_of(html, low.id)
    end

    test "sort=difficulty orders D0 before D5", %{conn: conn, ws: ws} do
      {:ok, hard} = Ash.create(Issue, %{title: "d5-task", workspace_id: ws.id, difficulty: 5})
      {:ok, easy} = Ash.create(Issue, %{title: "d0-task", workspace_id: ws.id, difficulty: 0})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{sort: :difficulty}}")

      assert index_of(html, easy.id) < index_of(html, hard.id)
    end

    test "sort=difficulty pushes unrated issues to the end, not the start", %{
      conn: conn,
      ws: ws
    } do
      {:ok, unrated} = Ash.create(Issue, %{title: "unrated-task", workspace_id: ws.id})
      {:ok, easy} = Ash.create(Issue, %{title: "d0-task", workspace_id: ws.id, difficulty: 0})
      {:ok, hard} = Ash.create(Issue, %{title: "d5-task", workspace_id: ws.id, difficulty: 5})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{sort: :difficulty}}")

      assert index_of(html, easy.id) < index_of(html, hard.id)
      assert index_of(html, hard.id) < index_of(html, unrated.id)
    end

    test "sort=created orders newest-created first", %{conn: conn, ws: ws} do
      {:ok, first} = Ash.create(Issue, %{title: "created-first", workspace_id: ws.id})
      {:ok, second} = Ash.create(Issue, %{title: "created-second", workspace_id: ws.id})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{sort: :created}}")

      assert index_of(html, second.id) < index_of(html, first.id)
    end

    test "sort=updated orders most-recently-updated first", %{conn: conn, ws: ws} do
      {:ok, stale} = Ash.create(Issue, %{title: "stale-task", workspace_id: ws.id})
      {:ok, fresh} = Ash.create(Issue, %{title: "fresh-task", workspace_id: ws.id})
      {:ok, _} = Ash.update(stale, %{title: "stale-task-touched"}, action: :update)

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{sort: :updated}}")

      assert index_of(html, stale.id) < index_of(html, fresh.id)
    end

    test "the default sort is by status: active, merging, verifying, queued, backlog",
         %{conn: conn, ws: ws} do
      # Created in reverse so neither creation nor update order explains the result.
      backlog = new_issue(ws, "s-backlog")
      queued = ws |> new_issue("s-queued") |> put_state!(:queued)
      verifying = ws |> new_issue("s-verifying") |> put_state!(:verifying)
      merging = ws |> new_issue("s-merging") |> put_state!(:merging)
      active = ws |> new_issue("s-active") |> put_state!(:active)
      # Touch the backlog row last, so "last updated" would put it first.
      {:ok, _} = Ash.update(backlog, %{title: "s-backlog-touched"}, action: :update)

      {:ok, view, html} = live_tasks(conn, ~p"/tasks")

      assert has_element?(view, ~s(#tasks-filter-sort option[value="status"][selected]))

      assert row_order(html) == Enum.map([active, merging, verifying, queued, backlog], & &1.id)
    end

    test "status sort puts closed last under All", %{conn: conn, ws: ws} do
      closed = ws |> new_issue("s-closed", %{priority: 0}) |> put_state!(:closed)
      backlog = new_issue(ws, "s-backlog", %{priority: 4})
      active = ws |> new_issue("s-active", %{priority: 4}) |> put_state!(:active)

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{state: :all}}")

      assert row_order(html) == [active.id, backlog.id, closed.id]
    end

    test "within a status, P0 comes before P4, then the most recently updated",
         %{conn: conn, ws: ws} do
      p3_old = new_issue(ws, "p3-old", %{priority: 3})
      p3_new = new_issue(ws, "p3-new", %{priority: 3})
      p0 = new_issue(ws, "p0", %{priority: 0})
      {:ok, p3_new} = Ash.update(p3_new, %{title: "p3-new-touched"}, action: :update)

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks")

      assert row_order(html) == [p0.id, p3_new.id, p3_old.id]
    end

    test "status order holds across pages (sorted in the query, not per page)",
         %{conn: conn, ws: ws} do
      # The active ticket is the stalest row: last-updated order would put it
      # on page 2.
      active = ws |> new_issue("stale-but-active") |> put_state!(:active)

      for n <- 1..30, do: new_issue(ws, "backlog-#{n}")

      {:ok, view, html} = live_tasks(conn, ~p"/tasks")
      assert List.first(row_order(html)) == active.id

      {:ok, _view, html2} = live_tasks(conn, ~p"/tasks?#{%{page: 2}}")
      refute html2 =~ active.id
      assert length(row_order(html2)) == 6

      {:ok, _view, by_updated} = live_tasks(conn, ~p"/tasks?#{%{sort: :updated, page: 2}}")
      assert by_updated =~ active.id
      assert has_element?(view, "span", "1 / 2")
    end

    defp row_order(html) do
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("#tasks li a[href^='/tasks/']")
      |> Enum.flat_map(&LazyHTML.attribute(&1, "href"))
      |> Enum.map(&String.replace_prefix(&1, "/tasks/", ""))
    end

    defp index_of(html, needle) do
      {pos, _len} = :binary.match(html, needle)
      pos
    end
  end

  describe "URL-persisted state" do
    test "every filter, search, sort and page param round-trips through a reload",
         %{conn: conn, ws: ws} do
      {:ok, target} =
        Ash.create(Issue, %{
          title: "round-trip-me",
          workspace_id: ws.id,
          issue_type: :bug,
          priority: 1,
          difficulty: 2,
          repo: "org/tonic"
        })

      params = %{
        q: "round-trip",
        workspace: ws.id,
        type: :bug,
        priority: 1,
        difficulty: 2,
        repo: "org/tonic",
        sort: :priority,
        page: 1
      }

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{params}")
      assert html =~ target.id

      # Simulate a reload with the exact same URL.
      {:ok, _view2, html2} = live_tasks(conn, ~p"/tasks?#{params}")
      assert html2 =~ target.id
    end

    test "the form's filters and sort land in the URL, and a reload restores them",
         %{conn: conn, ws: ws} do
      target = new_issue(ws, "round-trip-bug", %{issue_type: :bug, priority: 1})
      _other = new_issue(ws, "not-a-bug", %{issue_type: :chore, priority: 1})

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks?#{%{state: :backlog}}")

      view
      |> form("#tasks-filter-form", %{"type" => "bug", "priority" => "1", "sort" => "updated"})
      |> render_change()

      path = assert_patch(view)
      uri = URI.parse(path)

      assert URI.decode_query(uri.query) == %{
               "page" => "1",
               "priority" => "1",
               "sort" => "updated",
               "state" => "backlog",
               "type" => "bug"
             }

      {:ok, view2, html2} = live_tasks(conn, path)
      assert html2 =~ target.id
      refute html2 =~ "not-a-bug"
      assert has_element?(view2, ~s(#tasks-filter-type option[value="bug"][selected]))
      assert has_element?(view2, ~s(#tasks-filter-priority option[value="1"][selected]))
      assert has_element?(view2, ~s(#tasks-filter-sort option[value="updated"][selected]))
      assert has_element?(view2, ~s(#tasks-state-tabs a[aria-current="page"]), "Backlog")
      assert has_element?(view2, "#tasks-chip-type")
      assert has_element?(view2, "#tasks-chip-priority")
    end

    test "a search typed into the box round-trips through the URL", %{conn: conn, ws: ws} do
      target = new_issue(ws, "needle in the haystack")
      _other = new_issue(ws, "just hay")

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")

      view |> form("#tasks-filter-form", %{"q" => "needle"}) |> render_change()
      path = assert_patch(view, ~p"/tasks?#{%{page: 1, q: "needle"}}")

      {:ok, view2, html2} = live_tasks(conn, path)
      assert html2 =~ target.id
      refute html2 =~ "just hay"
      assert has_element?(view2, ~s(#tasks-search[value="needle"]))
      assert has_element?(view2, "#tasks-chip-q", "needle")
    end

    test "changing a filter resets the page to 1", %{conn: conn, ws: ws} do
      for n <- 1..30 do
        {:ok, _} = Ash.create(Issue, %{title: "page-task-#{n}", workspace_id: ws.id})
      end

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks?#{%{page: 2}}")

      view
      |> form("#tasks-filter-form", %{"type" => "bug"})
      |> render_change()

      assert_patch(view, ~p"/tasks?#{%{page: 1, type: :bug}}")
      html = render_async(view, @async_timeout)
      refute html =~ ~s(href="/tasks?page=2)
    end

    test "changing a filter via the form preserves the currently-active state tab", %{
      conn: conn,
      ws: ws
    } do
      {:ok, open_bug} =
        Ash.create(Issue, %{title: "open-bug", workspace_id: ws.id, issue_type: :bug})

      {:ok, closed_bug} =
        Ash.create(Issue, %{title: "closed-bug", workspace_id: ws.id, issue_type: :bug})

      {:ok, _} = Ash.update(closed_bug, %{}, action: :close)

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks?#{%{state: :backlog}}")

      view
      |> form("#tasks-filter-form", %{"type" => "bug"})
      |> render_change()

      assert_patch(view, ~p"/tasks?#{%{page: 1, state: :backlog, type: :bug}}")
      html = render_async(view, @async_timeout)
      assert html =~ open_bug.id
      refute html =~ closed_bug.id
    end
  end

  describe "clear filters" do
    test "the clear-filters control resets to defaults", %{conn: conn, ws: ws} do
      {:ok, matching} =
        Ash.create(Issue, %{title: "matches-filter", workspace_id: ws.id, priority: 1})

      {:ok, other} =
        Ash.create(Issue, %{title: "other-priority", workspace_id: ws.id, priority: 3})

      {:ok, view, html} = live_tasks(conn, ~p"/tasks?#{%{priority: 1}}")
      assert html =~ ~s(id="tasks-clear-filters")
      refute html =~ other.id

      view |> element("#tasks-clear-filters") |> render_click()
      html = render_async(view, @async_timeout)

      assert html =~ matching.id
      assert html =~ other.id
      refute html =~ ~s(id="tasks-clear-filters")
    end

    test "no chips and no clear control when nothing is filtered", %{conn: conn} do
      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")

      refute has_element?(view, "#tasks-active-filters")
      refute has_element?(view, "#tasks-clear-filters")
    end

    test "each active filter shows as a chip whose × removes only that filter",
         %{conn: conn, ws: ws} do
      target = new_issue(ws, "bug-p1", %{issue_type: :bug, priority: 1, difficulty: 2})
      other_priority = new_issue(ws, "bug-p3", %{issue_type: :bug, priority: 3, difficulty: 2})

      params = %{state: :backlog, type: :bug, priority: 1, difficulty: 2, sort: :updated}
      {:ok, view, html} = live_tasks(conn, ~p"/tasks?#{params}")

      assert html =~ target.id
      refute html =~ other_priority.id

      assert has_element?(view, "#tasks-chip-type", "Bug")
      assert has_element?(view, "#tasks-chip-priority", "P1")
      assert has_element?(view, "#tasks-chip-difficulty", "D2")
      # State has its tabs and sort is not a filter: neither is a chip.
      refute has_element?(view, "#tasks-chip-state")
      refute has_element?(view, "#tasks-chip-sort")

      view |> element("#tasks-chip-priority") |> render_click()

      assert_patch(
        view,
        ~p"/tasks?#{%{page: 1, state: :backlog, type: :bug, difficulty: 2, sort: :updated}}"
      )

      html = render_async(view, @async_timeout)
      assert html =~ target.id
      assert html =~ other_priority.id
      refute has_element?(view, "#tasks-chip-priority")
      assert has_element?(view, "#tasks-chip-type")
    end

    test "Clear all drops every filter but keeps the state tab and sort",
         %{conn: conn, ws: ws} do
      _bug = new_issue(ws, "a-bug", %{issue_type: :bug})
      chore = new_issue(ws, "a-chore", %{issue_type: :chore})

      {:ok, view, html} =
        live_tasks(conn, ~p"/tasks?#{%{state: :backlog, type: :bug, q: "a-", sort: :created}}")

      refute html =~ chore.id

      view |> element("#tasks-clear-filters") |> render_click()
      assert_patch(view, ~p"/tasks?#{%{page: 1, state: :backlog, sort: :created}}")

      html = render_async(view, @async_timeout)
      assert html =~ chore.id
      refute has_element?(view, "#tasks-active-filters")
    end

    test "the empty state names the active filters", %{conn: conn, ws: ws} do
      {:ok, _task} = Ash.create(Issue, %{title: "present", workspace_id: ws.id, priority: 2})

      {:ok, _view, html} = live_tasks(conn, ~p"/tasks?#{%{priority: 0}}")

      assert html =~ ~s(id="tasks-empty")
      assert html =~ "priority: P0"
      assert html =~ ~s(id="tasks-empty-clear-filters")
    end
  end

  describe "more filters disclosure" do
    test "difficulty, repo and parent sit behind a closed More filters panel by default",
         %{conn: conn} do
      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")

      assert has_element?(view, ~s(#tasks-more-filters[data-open="false"].hidden))
      assert has_element?(view, "#tasks-more-filters #tasks-filter-difficulty")
      assert has_element?(view, "#tasks-more-filters #tasks-filter-repo")
      assert has_element?(view, "#tasks-more-filters #tasks-filter-epic")
      assert has_element?(view, ~s(#tasks-more-filters-toggle[aria-expanded="false"]))

      # The primary filters stay visible outside the panel.
      refute has_element?(view, "#tasks-more-filters #tasks-filter-type")
      refute has_element?(view, "#tasks-more-filters #tasks-filter-priority")
      refute has_element?(view, "#tasks-more-filters #tasks-filter-workspace")
    end

    test "the toggle opens and closes the panel", %{conn: conn} do
      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")

      view |> element("#tasks-more-filters-toggle") |> render_click()
      assert has_element?(view, ~s(#tasks-more-filters[data-open="true"]))
      refute has_element?(view, "#tasks-more-filters.hidden")
      assert has_element?(view, ~s(#tasks-more-filters-toggle[aria-expanded="true"]))

      view |> element("#tasks-more-filters-toggle") |> render_click()
      assert has_element?(view, ~s(#tasks-more-filters[data-open="false"].hidden))
    end

    test "the panel opens itself and counts when one of its filters is set",
         %{conn: conn} do
      {:ok, view, _html} = live_tasks(conn, ~p"/tasks?#{%{repo: "org/tonic", difficulty: 3}}")

      assert has_element?(view, ~s(#tasks-more-filters[data-open="true"]))
      assert has_element?(view, "#tasks-more-filters-count", "2")
    end

    test "a hidden filter survives a change to a visible one", %{conn: conn, ws: ws} do
      hard_bug = new_issue(ws, "hard-bug", %{issue_type: :bug, difficulty: 4})
      _easy_bug = new_issue(ws, "easy-bug", %{issue_type: :bug, difficulty: 1})

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks?#{%{difficulty: 4}}")
      # Close the panel; the difficulty select is still in the form.
      view |> element("#tasks-more-filters-toggle") |> render_click()

      view |> form("#tasks-filter-form", %{"type" => "bug"}) |> render_change()
      assert_patch(view, ~p"/tasks?#{%{page: 1, type: :bug, difficulty: 4}}")

      html = render_async(view, @async_timeout)
      assert html =~ hard_bug.id
      refute html =~ "easy-bug"
    end
  end

  # bd-y9civj: the result page and the filter-option lists (workspaces/
  # epics/repos) both used to run synchronously in mount/handle_params. They
  # now arrive by `start_async/3` on the connected mount only.
  describe "the async load" do
    setup do
      :meck.new(WardmastWeb.TaskIndexLive, [:passthrough, :no_link])
      on_exit(fn -> :meck.unload(WardmastWeb.TaskIndexLive) end)
      :ok
    end

    test "the dead render shows the loading state and reads nothing", %{conn: conn} do
      test = self()

      :meck.expect(WardmastWeb.TaskIndexLive, :load_tasks, fn f, page ->
        send(test, :tasks_read)
        :meck.passthrough([f, page])
      end)

      :meck.expect(WardmastWeb.TaskIndexLive, :load_filter_options, fn ->
        send(test, :filter_options_read)
        :meck.passthrough([])
      end)

      doc = conn |> get(~p"/tasks") |> html_response(200) |> LazyHTML.from_document()

      assert doc |> LazyHTML.query(~s(#tasks-panel[data-state="loading"])) |> Enum.count() == 1
      assert doc |> LazyHTML.query("#tasks-loading") |> Enum.count() == 1
      refute_received :tasks_read
      refute_received :filter_options_read
    end

    test "renders a loading skeleton before the async task load lands, then the data",
         %{conn: conn, ws: ws} do
      {:ok, task} = Ash.create(Issue, %{title: "loading-task", workspace_id: ws.id})
      test = self()

      :meck.expect(WardmastWeb.TaskIndexLive, :load_tasks, fn f, page ->
        result = :meck.passthrough([f, page])
        send(test, {:loading_tasks, self()})

        receive do
          :release -> :ok
        after
          1_000 -> send(test, {:unreleased_tasks_load, self()})
        end

        result
      end)

      {:ok, view, _html} = live(conn, ~p"/tasks")
      assert_receive {:loading_tasks, loader}

      assert has_element?(view, ~s(#tasks-panel[data-state="loading"]))
      assert has_element?(view, "#tasks-loading")
      refute has_element?(view, "#tasks-empty")

      send(loader, :release)
      html = render_async(view, @async_timeout)

      assert has_element?(view, ~s(#tasks-panel[data-state="loaded"]))
      refute has_element?(view, "#tasks-loading")
      assert html =~ task.id
      refute_received {:unreleased_tasks_load, _}
    end

    @tag :capture_log
    test "a failed task-page load renders an inline error, and Retry recovers",
         %{conn: conn, ws: ws} do
      {:ok, task} = Ash.create(Issue, %{title: "behind-the-error", workspace_id: ws.id})

      :meck.expect(WardmastWeb.TaskIndexLive, :load_tasks, fn _f, _page ->
        raise "database is locked"
      end)

      {:ok, view, _html} = live(conn, ~p"/tasks")
      render_async(view, @async_timeout)

      assert has_element?(view, ~s(#tasks-panel[data-state="error"]))
      assert has_element?(view, "#tasks-error", "database is locked")
      assert has_element?(view, "#tasks-retry")
      refute has_element?(view, "#tasks-loading")

      :meck.expect(WardmastWeb.TaskIndexLive, :load_tasks, fn f, page ->
        :meck.passthrough([f, page])
      end)

      view |> element("#tasks-retry") |> render_click()
      html = render_async(view, @async_timeout)

      refute has_element?(view, "#tasks-error")
      assert has_element?(view, ~s(#tasks-panel[data-state="loaded"]))
      assert html =~ task.id
    end

    @tag :capture_log
    test "a lifecycle refresh that fails keeps the last page on screen and says so", %{
      conn: conn,
      ws: ws
    } do
      {:ok, task} = Ash.create(Issue, %{title: "was-on-the-page", workspace_id: ws.id})

      {:ok, view, _html} = live(conn, ~p"/tasks")
      render_async(view, @async_timeout)
      assert has_element?(view, "#tasks", task.id)

      :meck.expect(WardmastWeb.TaskIndexLive, :load_tasks, fn _f, _page ->
        raise "database is locked"
      end)

      Phoenix.PubSub.broadcast(Wardmast.PubSub, "tasks", {:task_lifecycle, :updated, task})
      :sys.get_state(view.pid)
      render_async(view, @async_timeout)

      assert has_element?(view, "#tasks-error", "database is locked")
      assert has_element?(view, "#tasks", task.id)
    end

    @tag :capture_log
    test "a failed filter-options load renders an inline error, and Retry recovers",
         %{conn: conn, ws: ws} do
      :meck.expect(WardmastWeb.TaskIndexLive, :load_filter_options, fn ->
        raise "database is locked"
      end)

      {:ok, view, _html} = live(conn, ~p"/tasks")
      render_async(view, @async_timeout)

      assert has_element?(view, "#tasks-filter-options-error", "database is locked")
      assert has_element?(view, "#tasks-filter-options-retry")

      :meck.expect(WardmastWeb.TaskIndexLive, :load_filter_options, fn ->
        :meck.passthrough([])
      end)

      view |> element("#tasks-filter-options-retry") |> render_click()
      html = render_async(view, @async_timeout)

      refute html =~ ~s(id="tasks-filter-options-error")
      assert html =~ ws.name
    end

    test "navigating to a new page while a refresh is in flight lands on the requested page, not the stale one",
         %{conn: conn, ws: ws} do
      for n <- 1..30 do
        {:ok, _} = Ash.create(Issue, %{title: "page-task-#{n}", workspace_id: ws.id})
      end

      {:ok, view, _html} = live_tasks(conn, ~p"/tasks")
      test = self()

      :meck.expect(WardmastWeb.TaskIndexLive, :load_tasks, fn f, page ->
        result = :meck.passthrough([f, page])
        send(test, {:loading, self(), page})

        receive do
          :release -> :ok
        after
          1_000 -> send(test, {:unreleased, self()})
        end

        result
      end)

      # A lifecycle broadcast starts a page-1 refresh that we hold in flight.
      Phoenix.PubSub.broadcast(Wardmast.PubSub, "tasks", {:task_lifecycle, :updated, ws})
      assert_receive {:loading, first_loader, 1}

      # While that read is in flight, the user pages forward. `fetch_tasks/1`
      # coalesces this into the in-flight read instead of starting a second
      # one, so no second `:loading` message arrives yet.
      view |> element("a", "Next") |> render_click()
      assert_patch(view, ~p"/tasks?#{%{page: 2}}")
      refute_received {:loading, _, 2}

      # Releasing the stale page-1 read must not snap `@page` back to 1 — it
      # should be discarded, and the queued page-2 read should fire instead.
      send(first_loader, :release)
      assert_receive {:loading, second_loader, 2}
      send(second_loader, :release)

      render_async(view, @async_timeout)

      assert has_element?(view, ~s(#tasks-panel[data-state="loaded"]))
      assert has_element?(view, "span", "2 / 2")
      refute_received {:unreleased, _}
    end
  end

  describe "filter-option loading tolerance" do
    setup do
      :meck.new(WardmastWeb.TaskIndexLive, [:passthrough, :no_link])
      on_exit(fn -> :meck.unload(WardmastWeb.TaskIndexLive) end)
      :ok
    end

    test "an active workspace filter from the URL survives an unrelated filter change while options are still loading",
         %{conn: conn, ws: ws} do
      test = self()

      :meck.expect(WardmastWeb.TaskIndexLive, :load_filter_options, fn ->
        result = :meck.passthrough([])
        send(test, {:loading_filter_options, self()})

        receive do
          :release -> :ok
        after
          1_000 -> send(test, {:unreleased_filter_options, self()})
        end

        result
      end)

      {:ok, view, _html} = live(conn, ~p"/tasks?#{%{workspace: ws.id}}")
      assert_receive {:loading_filter_options, loader}

      # The workspace list is still `[]` at this point — without keeping the
      # URL's workspace id as a synthetic option, this change would submit
      # `workspace=""` and drop the filter (bd-y9civj).
      view
      |> form("#tasks-filter-form", %{"type" => "bug"})
      |> render_change()

      assert_patch(view, ~p"/tasks?#{%{page: 1, workspace: ws.id, type: :bug}}")

      send(loader, :release)
      render_async(view, @async_timeout)
      refute_received {:unreleased_filter_options, _}
    end
  end
end
