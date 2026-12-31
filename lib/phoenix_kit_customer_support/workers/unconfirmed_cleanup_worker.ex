defmodule PhoenixKitCustomerSupport.Workers.UnconfirmedCleanupWorker do
  @moduledoc """
  Daily cleanup of unconfirmed guest requests
  (`PhoenixKitCustomerSupport.UnconfirmedRequests.run_cleanup/0`).

  Scheduled by the module's `oban_crons/0`, which `mix phoenix_kit.install` /
  `mix phoenix_kit.update` write into the host's crontab. The entry is there
  whether or not anything is to be deleted: the run does nothing while the
  module is disabled or the cleanup setting is off (the default). Runs in
  core's `default` queue.
  """

  # States written out, without `:suspended`: an Oban schema older than version
  # 14 has no such state, the insert would fail, and cron would lose every job
  # of that minute with it (`PhoenixKit.ObanSchema`).
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: 3600, states: [:available, :scheduled, :executing, :retryable, :completed]]

  alias PhoenixKitCustomerSupport.UnconfirmedRequests

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    {:ok, _count} = UnconfirmedRequests.run_cleanup()
    :ok
  end
end
