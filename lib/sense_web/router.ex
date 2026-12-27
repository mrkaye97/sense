defmodule SenseWeb.Router do
  use SenseWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {SenseWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :extend_signed_in_session
  end

  # The cookie is only sent again, with a new expiry date, when the session is written to.
  defp extend_signed_in_session(conn, _options) do
    case get_session(conn, :user_id) do
      nil -> conn
      user_id -> put_session(conn, :user_id, user_id)
    end
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :signed_in_api do
    plug SenseWeb.RequireApiToken
  end

  get "/up", SenseWeb.HealthController, :show

  # Sure's two apps decide these paths and what they answer. The Swift app refuses a
  # whole answer when a field is missing, or when an id isn't a UUID.
  scope "/api/v1", SenseWeb.Api do
    pipe_through :api

    post "/auth/login", AuthController, :login
    post "/auth/refresh", AuthController, :refresh
    get "/auth/sso_providers", AuthController, :sso_providers

    pipe_through :signed_in_api

    get "/accounts", AccountsController, :index
    get "/accounts/:id", AccountsController, :show
    get "/balances", AccountsController, :balances
    get "/holdings", AccountsController, :holdings
    get "/trades", AccountsController, :trades
    get "/balance_sheet", AccountsController, :balance_sheet

    get "/transactions", TransactionsController, :index
    post "/transactions", TransactionsController, :create
    get "/transactions/:id", TransactionsController, :show
    patch "/transactions/:id", TransactionsController, :update
    delete "/transactions/:id", TransactionsController, :delete

    get "/transactions/:id/split", SplitsController, :show
    post "/transactions/:id/split", SplitsController, :save
    patch "/transactions/:id/split", SplitsController, :save
    delete "/transactions/:id/split", SplitsController, :delete

    get "/categories", CategoriesController, :index
    get "/merchants", CategoriesController, :merchants
    get "/tags", CategoriesController, :tags

    get "/budgets", BudgetsController, :index
    get "/budgets/:id", BudgetsController, :show
    get "/budget_categories", BudgetsController, :categories
    get "/budget_categories/:id", BudgetsController, :category

    get "/cash_flow", CashFlowController, :show
    get "/family_settings", CashFlowController, :family_settings
    get "/insights", CashFlowController, :insights
  end

  scope "/", SenseWeb do
    pipe_through :browser

    get "/sign-in", SessionController, :new
    post "/sign-in", SessionController, :create
    delete "/sign-out", SessionController, :delete
    get "/sessions/new", SessionController, :redirect_from_sure_address
    get "/transactions/export", TransactionsExportController, :show
    get "/forgot-password", PasswordController, :forgot
    post "/forgot-password", PasswordController, :send_link
    get "/reset-password", PasswordController, :choose
    post "/reset-password", PasswordController, :reset
    post "/settings/password", PasswordController, :change
    get "/sign-up", SignUpController, :new
    post "/sign-up", SignUpController, :create
    get "/sign-up/:invite_id", SignUpController, :new
    post "/sign-up/:invite_id", SignUpController, :create

    live_session :signed_in, on_mount: SenseWeb.RequireSignedInUser do
      live "/", DashboardLive
      live "/accounts", AccountsLive
      live "/accounts/:id", AccountLive
      live "/transactions", TransactionsLive
      live "/budgets", BudgetsLive
      live "/spending", SpendingLive
      live "/income", IncomeLive
      live "/investments", InvestmentsLive
      live "/categories/:id", CategoryLive
      live "/retirement", RetirementLive
      live "/rules", RulesLive
      live "/import", ImportLive
      live "/invite", InviteLive
      live "/settings", SettingsLive
    end
  end
end
