import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/kinetix_matching start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :kinetix_matching, KinetixMatchingWeb.Endpoint, server: true
end

config :kinetix_matching, KinetixMatchingWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

config :logger, :default_formatter, format: {KinetixMatching.Observability.LogFormatter, :format}

case System.get_env("LOG_LEVEL") do
  nil ->
    :ok

  "" ->
    :ok

  level when level in ~w(emergency alert critical error warning notice info debug) ->
    config :logger, level: String.to_existing_atom(level)

  other ->
    raise "LOG_LEVEL is #{inspect(other)}, which is not a Logger level. " <>
            "Use one of: emergency alert critical error warning notice info debug."
end

required = fn name, what ->
  case System.get_env(name) do
    value when is_binary(value) and value != "" -> value
    _missing -> raise "environment variable #{name} is missing: #{what}"
  end
end

if config_env() != :test do
  config :kinetix_matching, KinetixMatching.Clients.IdentityGrpc,
    host:
      required.(
        "IDENTITY_GRPC_HOST",
        "the host:port of identity's gRPC server, asked for a courier's vehicle and standing"
      )

  config :kinetix_matching, KinetixMatching.Clients.OrderGrpc,
    host:
      required.("ORDER_GRPC_HOST", "the host:port of order's gRPC server, told of every delivery")

  case System.get_env("NOTIFICATION_GRPC_HOST") do
    host when is_binary(host) and host != "" ->
      config :kinetix_matching, KinetixMatching.Clients.NotificationGrpc, host: host

    _unset ->
      :ok
  end

  config :kinetix_matching,
         :time_zone,
         required.("KINETIX_TIME_ZONE", "the IANA zone the platform's day is counted in")

  case System.get_env("REDIS_HOST") do
    host when is_binary(host) and host != "" ->
      config :kinetix_matching, KinetixMatching.Tracking.RedisPositionPublisher,
        host: host,
        port:
          String.to_integer(
            required.("REDIS_PORT", "Redis TCP port for courier live position Pub/Sub")
          ),
        username: System.get_env("REDIS_USER"),
        password:
          required.("REDIS_PASSWORD", "Redis ACL password for courier live position Pub/Sub")

    _unset ->
      :ok
  end
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :kinetix_matching, KinetixMatching.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  config :kinetix_matching, KinetixMatching.Storage.S3,
    endpoint: System.fetch_env!("OBJECT_STORE_ENDPOINT"),
    public_url: System.fetch_env!("OBJECT_STORE_PUBLIC_URL"),
    bucket: System.fetch_env!("OBJECT_STORE_POD_BUCKET"),
    region: System.fetch_env!("OBJECT_STORE_REGION"),
    access_key: System.fetch_env!("OBJECT_STORE_ACCESS_KEY"),
    secret_key: System.fetch_env!("OBJECT_STORE_SECRET_KEY")

  host =
    required.(
      "PHX_HOST",
      "the public host of this endpoint's URL, which a browser socket's Origin must match"
    )

  config :kinetix_matching, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :kinetix_matching, KinetixMatchingWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :kinetix_matching, KinetixMatchingWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :kinetix_matching, KinetixMatchingWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Here is an example configuration for Mailgun:
  #
  #     config :kinetix_matching, KinetixMatching.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # Most non-SMTP adapters require an API client. Swoosh supports Req, Hackney,
  # and Finch out-of-the-box. This configuration is typically done at
  # compile-time in your config/prod.exs:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Req
  #
  # See https://swoosh.hexdocs.pm/Swoosh.html#module-installation for details.
end
