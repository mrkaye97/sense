defmodule Sense.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      SenseWeb.Telemetry,
      Sense.Repo,
      {DNSCluster, query: Application.get_env(:sense, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Sense.PubSub},
      {Oban, Application.fetch_env!(:sense, Oban)},
      # Start to serve requests, typically the last entry
      SenseWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Sense.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    SenseWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
