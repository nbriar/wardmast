defmodule Wardmast.Worker.ResumeAttemptCountTest do
  @moduledoc """
  nbriar/wardmast#11: a resume out of a run the ReviewGate sent back is the
  next review round, not another attempt at a crashed run, so it does not
  spend the `run_crashed` resume budget (`Issue.attention_resume_attempts`).
  A resume out of a crashed or interrupted run still does.
  """
  use Wardmast.DataCase, async: false

  import Wardmast.LifecycleFixtures, only: [put_state!: 2]

  alias Wardmast.Tasks.{Issue, Workspace}
  alias Wardmast.Worker
  alias Wardmast.Workers.Run

  setup do
    {:ok, ws} =
      Ash.create(Workspace, %{
        name: "resume-count-#{System.unique_integer([:positive])}",
        prefix: "rc"
      })

    {:ok, task} =
      Ash.create(Issue, %{title: "resume count", workspace_id: ws.id, issue_type: :feature})

    %{ws: ws, task: put_state!(task, :active)}
  end

  defp prior_run(ctx, attrs) do
    Ash.create!(
      Run,
      Map.merge(
        %{
          task_id: ctx.task.id,
          repo: "arbiter",
          workspace_id: ctx.ws.id,
          started_at: DateTime.add(DateTime.utc_now(), -600, :second),
          state: :finished
        },
        attrs
      )
    )
  end

  defp resume(ctx, prior) do
    {:ok, pid} =
      Worker.start(
        task_id: ctx.task.id,
        repo: "arbiter",
        workspace_id: ctx.ws.id,
        meta: %{resume: true, resumed_from_run_id: prior.id}
      )

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid, :normal) end)
    _ = Worker.state(pid)
    pid
  end

  defp attempts(ctx), do: Ash.get!(Issue, ctx.task.id).attention_resume_attempts

  for reason <- ["review_gate_rejected", ":review_gate_rejected", ":review_gate_inconclusive"] do
    test "a resume after a ReviewGate send-back (#{reason}) is not counted", ctx do
      prior = prior_run(ctx, %{outcome: :failed, failure_reason: unquote(reason)})

      resume(ctx, prior)

      assert attempts(ctx) == 0
    end
  end

  test "a resume after a crashed run is counted", ctx do
    prior = prior_run(ctx, %{outcome: :failed, failure_reason: "exit status 1"})

    resume(ctx, prior)

    assert attempts(ctx) == 1
  end

  test "a resume after an interrupted run is counted", ctx do
    prior = prior_run(ctx, %{outcome: :interrupted})

    resume(ctx, prior)

    assert attempts(ctx) == 1
  end
end
