defmodule KinetixMatching.CourierTelemetryServer do
  @moduledoc """
  gRPC Server Handler receiving DispatchCourier RPCs.
  """

  use GRPC.Server, service: KinetixMatching.Proto.Fleet.V1.CourierTelemetryService.Service

  require Logger

  alias Google.Protobuf.Timestamp
  alias KinetixMatching.Dispatch
  alias KinetixMatching.Dispatch.ShadowSnapshot
  alias KinetixMatching.Proto.Common.V1.ErrorDetail
  alias KinetixMatching.Proto.Fleet.V1.AnonymizedDispatchCourier
  alias KinetixMatching.Proto.Fleet.V1.AnonymizedDispatchOrder
  alias KinetixMatching.Proto.Fleet.V1.DispatchCourierResponse
  alias KinetixMatching.Proto.Fleet.V1.GetDispatchCallContextResponse
  alias KinetixMatching.Proto.Fleet.V1.GetDispatchShadowSnapshotResponse
  alias KinetixMatching.Tracking

  @spec dispatch_courier(
          KinetixMatching.Proto.Fleet.V1.DispatchCourierRequest.t(),
          GRPC.Server.Stream.t()
        ) :: DispatchCourierResponse.t()
  def dispatch_courier(request, _stream) do
    Logger.info(
      "[KinetixMatching gRPC Server] Received DispatchCourier for Order #{request.order_number} (ID: #{request.order_id})"
    )

    with {:ok, order} <-
           Dispatch.dispatch_for_order(
             request.order_number,
             request.merchant_principal_id,
             point(request.pickup_point),
             point(request.delivery_point),
             request.parcel_weight_grams,
             dispatch_context(request)
           ),
         {:ok, principal_id} <- payable_principal(order) do
      vehicle_plate = assigned_vehicle_plate(principal_id)

      Logger.info(
        "[KinetixMatching gRPC Server] Order #{order.id} assigned to courier #{principal_id}"
      )

      %DispatchCourierResponse{
        success: true,
        dispatch_ref: "DISP-" <> Integer.to_string(order.id),
        assigned_driver_principal_id: principal_id,
        vehicle: vehicle_plate,
        awb_number: order.awb_number || ""
      }
    else
      {:error, reason} -> refuse(request, reason)
    end
  end

  @spec get_dispatch_shadow_snapshot(
          KinetixMatching.Proto.Fleet.V1.GetDispatchShadowSnapshotRequest.t(),
          GRPC.Server.Stream.t()
        ) :: GetDispatchShadowSnapshotResponse.t()
  def get_dispatch_shadow_snapshot(request, _stream) do
    snapshot = ShadowSnapshot.capture(request.max_orders, request.max_couriers)

    %GetDispatchShadowSnapshotResponse{
      orders:
        Enum.map(snapshot.orders, fn item ->
          %AnonymizedDispatchOrder{
            order_index: item.order_index,
            weight_kg: item.weight_kg,
            pickup_lat: item.pickup_lat,
            pickup_lon: item.pickup_lon
          }
        end),
      couriers:
        Enum.map(snapshot.couriers, fn item ->
          %AnonymizedDispatchCourier{
            courier_index: item.courier_index,
            capacity_kg: item.capacity_kg,
            current_lat: item.current_lat,
            current_lon: item.current_lon
          }
        end),
      total_pending_orders: snapshot.total_pending_orders,
      total_online_couriers: snapshot.total_online_couriers,
      captured_at: %Timestamp{
        seconds: DateTime.to_unix(snapshot.captured_at, :second),
        nanos: elem(snapshot.captured_at.microsecond, 0) * 1_000
      }
    }
  end

  @spec get_dispatch_call_context(
          KinetixMatching.Proto.Fleet.V1.GetDispatchCallContextRequest.t(),
          GRPC.Server.Stream.t()
        ) :: GetDispatchCallContextResponse.t()
  def get_dispatch_call_context(request, _stream) do
    case Dispatch.get_by_order_number(request.order_number) do
      {:error, :not_found} ->
        %GetDispatchCallContextResponse{found: false}

      {:ok, delivery} ->
        %GetDispatchCallContextResponse{
          found: true,
          order_number: delivery.order_number || "",
          status: dispatch_call_status(delivery.status),
          courier_principal_id: delivery.courier_principal_id || "",
          merchant_principal_id: delivery.merchant_principal_id || "",
          delivered_at: to_timestamp(delivery.delivered_at)
        }
    end
  end

  @spec dispatch_call_status(KinetixMatching.Dispatch.Delivery.status() | nil) :: atom()
  defp dispatch_call_status(:pending), do: :DISPATCH_CALL_STATUS_PENDING
  defp dispatch_call_status(:assigned), do: :DISPATCH_CALL_STATUS_ASSIGNED
  defp dispatch_call_status(:picked_up), do: :DISPATCH_CALL_STATUS_PICKED_UP
  defp dispatch_call_status(:delivered), do: :DISPATCH_CALL_STATUS_DELIVERED
  defp dispatch_call_status(:cancelled), do: :DISPATCH_CALL_STATUS_CANCELLED
  defp dispatch_call_status(_other), do: :DISPATCH_CALL_STATUS_UNSPECIFIED

  @spec to_timestamp(DateTime.t() | nil) :: Timestamp.t() | nil
  defp to_timestamp(nil), do: nil

  defp to_timestamp(%DateTime{} = at) do
    %Timestamp{
      seconds: DateTime.to_unix(at, :second),
      nanos: elem(at.microsecond, 0) * 1_000
    }
  end

  @spec point(term()) :: KinetixMatching.Dispatch.point() | nil
  defp point(%{latitude: latitude, longitude: longitude})
       when is_float(latitude) and is_float(longitude) and
              (latitude != 0.0 or longitude != 0.0),
       do: {latitude, longitude}

  defp point(_absent), do: nil

  @spec dispatch_context(KinetixMatching.Proto.Fleet.V1.DispatchCourierRequest.t()) ::
          KinetixMatching.Dispatch.dispatch_context()
  defp dispatch_context(request) do
    {fee_minor, fee_currency} = money(request.shipping_fee)

    %{
      customer_principal_id: blank_to_nil(request.customer_principal_id),
      pickup_address: blank_to_nil(request.pickup_address_text),
      dropoff_address: blank_to_nil(request.delivery_address_text),
      merchant_store_name: blank_to_nil(request.merchant_store_name),
      recipient_name: blank_to_nil(request.recipient_name),
      shipping_service_tier: blank_to_nil(request.shipping_service_tier),
      shipping_fee_minor: fee_minor,
      shipping_fee_currency: fee_currency
    }
  end

  @spec blank_to_nil(term()) :: String.t() | nil
  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_other), do: nil

  @spec money(term()) :: {non_neg_integer() | nil, String.t() | nil}
  defp money(%{amount_minor: minor, currency: currency})
       when is_integer(minor) and minor >= 0 do
    case blank_to_nil(currency) do
      nil -> {nil, nil}
      code -> {minor, String.upcase(code)}
    end
  end

  defp money(_absent), do: {nil, nil}

  @spec payable_principal(KinetixMatching.Dispatch.Delivery.t()) ::
          {:ok, String.t()}
          | {:error, {:driver_not_payable, integer(), String.t()} | :identity_unavailable}
  defp payable_principal(%{courier_principal_id: principal_id} = order)
       when is_binary(principal_id) and principal_id != "" do
    case Tracking.courier_standing(principal_id) do
      {:ok, %{courier_principal_id: resolved}} when is_binary(resolved) and resolved != "" ->
        {:ok, resolved}

      {:error, :identity_unavailable} ->
        {:error, :identity_unavailable}

      {:error, _reason} ->
        {:error, {:driver_not_payable, order.id, principal_id}}
    end
  end

  defp payable_principal(order),
    do: {:error, {:driver_not_payable, order.id, ""}}

  @spec assigned_vehicle_plate(String.t()) :: String.t()
  defp assigned_vehicle_plate(courier_principal_id) do
    case Tracking.fetch_state(courier_principal_id) do
      {:ok, state} ->
        state.vehicle_plate || ""

      {:error, :not_found} ->
        case Tracking.courier_standing(courier_principal_id) do
          {:ok, standing} -> standing.vehicle_plate || ""
          {:error, _reason} -> ""
        end
    end
  end

  @spec refuse(KinetixMatching.Proto.Fleet.V1.DispatchCourierRequest.t(), term()) ::
          DispatchCourierResponse.t()
  defp refuse(request, reason) do
    {code, message} = describe(reason)

    Logger.warning(
      "[KinetixMatching gRPC Server] DispatchCourier refused for #{inspect(request.order_number)} " <>
        "(caller ref #{inspect(request.order_id)}): #{code} — #{message}"
    )

    %DispatchCourierResponse{
      success: false,
      dispatch_ref: "",
      assigned_driver_principal_id: "",
      assigned_driver_name: "",
      assigned_driver_phone: "",
      vehicle: "",
      error: %ErrorDetail{error_code: code, message: message}
    }
  end

  @spec describe(term()) :: {String.t(), String.t()} | no_return()
  defp describe(:blank_order_number),
    do: {"BLANK_ORDER_NUMBER", "order_number is required: a fleet job delivers a named order"}

  defp describe(:negative_parcel_weight),
    do: {"INVALID_PARCEL_WEIGHT", "parcel_weight_grams cannot be negative"}

  defp describe(:order_already_finished),
    do: {"ORDER_ALREADY_FINISHED", "that order has already been delivered or cancelled"}

  defp describe({:no_point, which}) do
    {
      "NO_POINT",
      "no #{which} point was given, so no driver can be chosen by distance. The caller owns the " <>
        "address and the point it resolves to; dispatch refuses rather than sending a courier to " <>
        "0,0, which is a real place in the Atlantic."
    }
  end

  defp describe(:not_found), do: {"NO_SUCH_ORDER", "no order with that id"}

  defp describe(:already_assigned),
    do: {"ALREADY_ASSIGNED", "that order already has a driver"}

  defp describe(:no_driver_available),
    do: {"NO_DRIVER_AVAILABLE", "no online driver is within range with enough capacity"}

  defp describe({:driver_not_payable, order_id, courier_principal_id}) do
    {
      "DRIVER_NOT_PAYABLE",
      "order #{order_id} is assigned to courier #{courier_principal_id}, who has no active identity principal and " <>
        "cannot be paid. The assignment stands; link or reassign the driver."
    }
  end

  defp describe(:identity_unavailable) do
    raise GRPC.RPCError,
      status: GRPC.Status.unavailable(),
      message: "identity service unavailable while verifying courier standing"
  end

  defp describe(%Ecto.Changeset{} = changeset) do
    details =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {msg, _opts} -> msg end)
      |> inspect()

    {"ASSIGNMENT_FAILED", "the assignment could not be written: #{details}"}
  end

  defp describe(other) do
    raise GRPC.RPCError,
      status: GRPC.Status.internal(),
      message: "dispatch failed in a way it does not answer for: #{inspect(other)}"
  end
end
