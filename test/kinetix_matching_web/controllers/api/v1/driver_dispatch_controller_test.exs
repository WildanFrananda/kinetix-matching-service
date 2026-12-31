defmodule KinetixMatchingWeb.Api.V1.DriverDispatchControllerTest do
  use KinetixMatchingWeb.ConnCase, async: false

  import KinetixMatching.DeliveryProof
  import KinetixMatching.TrackingFixtures

  alias KinetixMatching.Dispatch
  alias KinetixMatching.FakeIdentity
  alias KinetixMatching.FakeOrder
  alias KinetixMatching.Tracking
  alias KinetixMatching.Tracking.StateCache

  setup do
    Enum.each(StateCache.all(), &StateCache.delete(&1.courier_principal_id))
    :ok = FakeIdentity.start()
    :ok = FakeIdentity.reset()
    :ok = FakeOrder.start()
    :ok = FakeOrder.reset()
    :ok
  end

  defp principal, do: "principal-#{System.unique_integer([:positive])}"

  defp authed(sub, role \\ "courier") do
    build_conn()
    |> authenticate(sub: sub, role: role)
    |> put_req_header("accept", "application/json")
  end

  defp tracked_driver!(sub) do
    driver = active_driver_fixture(sub)
    {:ok, _} = Tracking.start_tracking(driver.id)
    {:ok, _} = Tracking.set_status(driver.id, :online)

    :ok =
      Tracking.track_location(driver.id, %{
        latitude: -6.2,
        longitude: 106.8,
        recorded_at: DateTime.utc_now()
      })

    on_exit(fn ->
      _ = Tracking.stop_tracking(driver.id)
      StateCache.delete(driver.id)
    end)

    driver
  end

  defp assign_new_order!(driver, overrides \\ %{}) do
    {:ok, _} = Tracking.set_status(driver.id, :online)

    {:ok, order} =
      Dispatch.create_order(
        Map.merge(
          %{
            pickup_latitude: -6.2,
            pickup_longitude: 106.8,
            dropoff_latitude: -6.9,
            dropoff_longitude: 107.6,
            weight_kg: 5,
            order_number: "ORD-#{System.unique_integer([:positive])}",
            merchant_principal_id: "merchant-principal-1",
            customer_principal_id: "customer-principal-1",
            pickup_address: "Jl. Merdeka No. 1, Jakarta",
            dropoff_address: "Jl. Braga No. 12, Bandung",
            merchant_store_name: "Kinetix Mart",
            recipient_name: "Andi Wijaya",
            shipping_service_tier: "REGULAR",
            shipping_fee_minor: 1_200_000,
            shipping_fee_currency: "IDR"
          },
          overrides
        )
      )

    {:ok, assigned} = Dispatch.assign_order_to_driver(order.id, driver.id)
    assigned
  end

  defp deliver_order!(driver, order) do
    {:ok, _} = Dispatch.mark_picked_up(order.id, driver.id)
    {:ok, delivered} = Dispatch.mark_delivered(order.id, driver.id, proof_for(order.id))
    delivered
  end

  describe "authentication and authorization" do
    test "refuses unauthenticated requests with 401" do
      body =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> get(~p"/api/v1/driver/dispatches")
        |> json_response(401)

      assert body["error"] == "unauthorized"
    end

    test "refuses non-courier roles with 403" do
      body =
        authed(principal(), "seller")
        |> get(~p"/api/v1/driver/dispatches")
        |> json_response(403)

      assert body["error"] == "forbidden"
    end

    test "refuses pending approval couriers with 403 pending_approval" do
      sub = principal()
      _pending = registered_driver_fixture(sub)

      body =
        authed(sub)
        |> get(~p"/api/v1/driver/dispatches")
        |> json_response(403)

      assert body["error"] == "pending_approval"
    end

    test "refuses accounts without a driver record with 404 no_driver_record" do
      body =
        authed(principal())
        |> get(~p"/api/v1/driver/dispatches")
        |> json_response(404)

      assert body["error"] == "no_driver_record"
    end

    test "returns 503 identity_unavailable when identity cannot be reached" do
      sub = principal()
      _driver = active_driver_fixture(sub)
      FakeIdentity.unreachable(true)
      on_exit(fn -> FakeIdentity.unreachable(false) end)

      body =
        authed(sub)
        |> get(~p"/api/v1/driver/dispatches")
        |> json_response(503)

      assert body["error"] == "identity_unavailable"
    end
  end

  describe "listing and filtering courier dispatches" do
    test "returns only the caller's dispatches with camelCase delivery context" do
      mine = principal()
      my_driver = tracked_driver!(mine)
      my_order = assign_new_order!(my_driver)

      theirs = principal()
      their_driver = tracked_driver!(theirs)
      _their_order = assign_new_order!(their_driver)

      body =
        authed(mine)
        |> get(~p"/api/v1/driver/dispatches")
        |> json_response(200)

      assert body["nextCursor"] == nil
      assert [item] = body["data"]
      assert item["id"] == my_order.id
      assert item["orderNumber"] == my_order.order_number
      assert item["status"] == "assigned"
      assert item["merchantPrincipalId"] == "merchant-principal-1"
      assert item["customerPrincipalId"] == "customer-principal-1"
      assert item["courierPrincipalId"] == my_driver.id
      assert item["pickupAddress"] == "Jl. Merdeka No. 1, Jakarta"
      assert item["dropoffAddress"] == "Jl. Braga No. 12, Bandung"
      assert item["merchantStoreName"] == "Kinetix Mart"
      assert item["recipientName"] == "Andi Wijaya"
      assert item["shippingServiceTier"] == "REGULAR"
      assert item["shippingFeeMinor"] == 1_200_000
      assert item["shippingFeeCurrency"] == "IDR"
    end

    test "filters active and delivered dispatches" do
      sub = principal()
      driver = tracked_driver!(sub)

      first = assign_new_order!(driver)
      delivered = deliver_order!(driver, first)
      active = assign_new_order!(driver)

      active_body =
        authed(sub)
        |> get(~p"/api/v1/driver/dispatches?status=active")
        |> json_response(200)

      assert Enum.map(active_body["data"], & &1["id"]) == [active.id]

      delivered_body =
        authed(sub)
        |> get(~p"/api/v1/driver/dispatches?status=delivered")
        |> json_response(200)

      assert Enum.map(delivered_body["data"], & &1["id"]) == [delivered.id]
      assert [delivered_item] = delivered_body["data"]
      assert delivered_item["podPhotoUrl"] == Dispatch.photo_for_review(delivered)
      assert String.contains?(delivered_item["podPhotoUrl"], "X-Amz-Signature=read")

      all_body =
        authed(sub)
        |> get(~p"/api/v1/driver/dispatches?status=all")
        |> json_response(200)

      assert Enum.map(all_body["data"], & &1["id"]) == [active.id, delivered.id]
    end

    test "paginates with limit and before cursor" do
      sub = principal()
      driver = tracked_driver!(sub)

      first = deliver_order!(driver, assign_new_order!(driver))
      second = deliver_order!(driver, assign_new_order!(driver))
      third = assign_new_order!(driver)

      page_one =
        authed(sub)
        |> get(~p"/api/v1/driver/dispatches?limit=2")
        |> json_response(200)

      assert Enum.map(page_one["data"], & &1["id"]) == [third.id, second.id]
      assert page_one["nextCursor"] == second.id

      page_two =
        authed(sub)
        |> get(~p"/api/v1/driver/dispatches?limit=2&before=#{page_one["nextCursor"]}")
        |> json_response(200)

      assert Enum.map(page_two["data"], & &1["id"]) == [first.id]
      assert page_two["nextCursor"] == nil
    end

    test "rejects invalid query parameters with 400" do
      sub = principal()
      _driver = active_driver_fixture(sub)

      assert %{"error" => "invalid_status"} =
               authed(sub)
               |> get(~p"/api/v1/driver/dispatches?status=bogus")
               |> json_response(400)

      assert %{"error" => "invalid_limit"} =
               authed(sub) |> get(~p"/api/v1/driver/dispatches?limit=0") |> json_response(400)

      assert %{"error" => "invalid_limit"} =
               authed(sub) |> get(~p"/api/v1/driver/dispatches?limit=101") |> json_response(400)

      assert %{"error" => "invalid_cursor"} =
               authed(sub) |> get(~p"/api/v1/driver/dispatches?before=abc") |> json_response(400)
    end
  end
end
