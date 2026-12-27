import Config

if System.get_env("PHX_SERVER") do
  config :sense, SenseWeb.Endpoint, server: true
end

config :sense, SenseWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

config :sense, signups_allowed: System.get_env("SIGNUPS_ALLOWED", "true") == "true"

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :sense, SenseWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/sense_web/router\.ex$"E,
        ~r"lib/sense_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  config :sense, Sense.Repo,
    hostname: System.fetch_env!("DB_HOST"),
    port: String.to_integer(System.get_env("DB_PORT", "5432")),
    username: System.fetch_env!("POSTGRES_USER"),
    password: System.fetch_env!("POSTGRES_PASSWORD"),
    database: System.fetch_env!("POSTGRES_DB"),
    pool_size: 10

  config :sense, SenseWeb.Endpoint,
    url: [host: System.fetch_env!("APP_DOMAIN"), port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}],
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE")

  if smtp_host = System.get_env("SMTP_HOST") do
    username = System.fetch_env!("SMTP_USERNAME")

    config :sense, email_from: System.get_env("SMTP_FROM", username)

    config :sense, Sense.Mailer,
      adapter: Swoosh.Adapters.SMTP,
      relay: smtp_host,
      port: String.to_integer(System.get_env("SMTP_PORT", "587")),
      username: username,
      password: System.fetch_env!("SMTP_PASSWORD"),
      auth: :always,
      tls: :always,
      tls_options: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: String.to_charlist(smtp_host),
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ],
        depth: 4
      ]
  end
end
