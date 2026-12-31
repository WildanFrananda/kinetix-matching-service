defmodule KinetixMatching.Clients.NotificationGrpcTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias KinetixMatching.Clients.NotificationGrpc
  alias KinetixMatching.Dispatch.Delivery
  alias KinetixMatching.NotificationServiceDouble
  alias KinetixMatching.NotificationServiceDoubleEndpoint
  alias KinetixMatching.Proto.Common.V1.IdempotencyKey
  alias KinetixMatching.Proto.Notification.V1.NotifyRequest

  @notification_name "kinetix-notification-double"

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "notification-grpc-test-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)

    previous_dir = System.get_env("KINETIX_PKI_DIR")
    previous_config = Application.get_env(:kinetix_matching, NotificationGrpc)

    System.put_env("KINETIX_PKI_DIR", dir)
    lookup = name_notification_double()

    on_exit(fn ->
      forget_notification_double(lookup)
      restore_dir(previous_dir)
      restore_config(previous_config)
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  test "an assignment push reaches notification over mutual TLS with TEMPLATE_COURIER_ASSIGNED",
       %{dir: dir} do
    port = serve_notification(dir, @notification_name)
    dial("#{@notification_name}:#{port}")
    NotificationServiceDouble.listen()

    order = %Delivery{
      id: 42,
      order_number: "ORD-PUSH-1",
      awb_number: "KX-PUSH-001",
      event_sequence: 2
    }

    assert NotificationGrpc.notify_courier_assigned("courier-principal", order) == :ok

    assert_receive {:notify,
                    %NotifyRequest{
                      recipient_principal_id: "courier-principal",
                      template: :TEMPLATE_COURIER_ASSIGNED,
                      params: %{
                        "order_id" => "42",
                        "order_number" => "ORD-PUSH-1",
                        "awb_number" => "KX-PUSH-001"
                      },
                      channels: [:CHANNEL_PUSH],
                      idempotency_key: %IdempotencyKey{key: "courier-assigned:42:2"}
                    }}
  end

  test "skips cleanly when NOTIFICATION_GRPC_HOST is unconfigured" do
    Application.delete_env(:kinetix_matching, NotificationGrpc)

    order = %Delivery{
      id: 43,
      order_number: "ORD-PUSH-2",
      awb_number: "KX-PUSH-002",
      event_sequence: 1
    }

    assert NotificationGrpc.notify_courier_assigned("courier-principal", order) == :ok
  end

  test "skips cleanly when order_number or awb_number is missing", %{dir: dir} do
    port = serve_notification(dir, @notification_name)
    dial("#{@notification_name}:#{port}")
    NotificationServiceDouble.listen()

    order = %Delivery{id: 44, order_number: nil, awb_number: "KX-PUSH-003", event_sequence: 1}

    assert NotificationGrpc.notify_courier_assigned("courier-principal", order) == :ok
    refute_received {:notify, _request}
  end

  test "notification presenting a certificate for another name is rejected", %{dir: dir} do
    port = serve_notification(dir, "kinetix-somebody-else")
    dial("#{@notification_name}:#{port}")
    NotificationServiceDouble.listen()

    order = %Delivery{
      id: 45,
      order_number: "ORD-PUSH-3",
      awb_number: "KX-PUSH-004",
      event_sequence: 2
    }

    log =
      capture_log(fn ->
        assert NotificationGrpc.notify_courier_assigned("courier-principal", order) ==
                 {:error, :unavailable}
      end)

    assert log =~ "could not reach #{@notification_name}:#{port} for delivery 45"
    refute_received {:notify, _request}
  end

  defp serve_notification(dir, server_name) do
    pki = chain([server_name])
    write_client_pki(dir, pki)
    port = closed_port()

    start_supervised!(
      {GRPC.Server.Supervisor,
       endpoint: NotificationServiceDoubleEndpoint,
       port: port,
       start_server: true,
       adapter_opts: [cred: GRPC.Credential.new(ssl: server_ssl(pki.server_config))]}
    )

    port
  end

  defp chain(server_names) do
    san =
      {:Extension, {2, 5, 29, 17}, false,
       Enum.map(server_names, &{:dNSName, String.to_charlist(&1)})}

    :public_key.pkix_test_data(%{
      server_chain: %{
        root: mesh_key(),
        intermediates: [],
        peer: [extensions: [san]] ++ mesh_key()
      },
      client_chain: %{root: mesh_key(), intermediates: [], peer: mesh_key()}
    })
  end

  defp mesh_key, do: [key: {:namedCurve, :secp256r1}, digest: :sha256]

  defp server_ssl(config) do
    [
      cert: Keyword.fetch!(config, :cert),
      key: Keyword.fetch!(config, :key),
      cacerts: Keyword.fetch!(config, :cacerts),
      verify: :verify_peer,
      fail_if_no_peer_cert: true,
      versions: [:"tlsv1.3", :"tlsv1.2"]
    ]
  end

  defp write_client_pki(dir, pki) do
    config = pki.client_config
    {key_type, key} = Keyword.fetch!(config, :key)

    File.write!(Path.join(dir, "tls.crt"), pem([{:Certificate, Keyword.fetch!(config, :cert)}]))
    File.write!(Path.join(dir, "tls.key"), pem([{key_type, key}]))

    File.write!(
      Path.join(dir, "ca.pem"),
      pem(Enum.map(Keyword.fetch!(config, :cacerts), &{:Certificate, &1}))
    )
  end

  defp pem(entries) do
    entries
    |> Enum.map(fn {type, der} -> {type, der, :not_encrypted} end)
    |> :public_key.pem_encode()
  end

  defp dial(host), do: Application.put_env(:kinetix_matching, NotificationGrpc, host: host)

  defp name_notification_double do
    lookup = :inet_db.res_option(:lookup)
    :ok = :inet_db.set_lookup([:file | List.delete(lookup, :file)])
    :ok = :inet_db.add_host({127, 0, 0, 1}, [String.to_charlist(@notification_name)])

    lookup
  end

  defp forget_notification_double(lookup) do
    :ok = :inet_db.del_host({127, 0, 0, 1})
    :ok = :inet_db.set_lookup(lookup)
  end

  defp closed_port do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :ok = :gen_tcp.close(socket)

    port
  end

  defp restore_dir(nil), do: System.delete_env("KINETIX_PKI_DIR")
  defp restore_dir(dir), do: System.put_env("KINETIX_PKI_DIR", dir)

  defp restore_config(nil), do: Application.delete_env(:kinetix_matching, NotificationGrpc)

  defp restore_config(config),
    do: Application.put_env(:kinetix_matching, NotificationGrpc, config)
end
