defmodule KinetixMatchingWeb.Events.Mapper do
  @moduledoc """
  Translates internal Dispatch/Tracking domain structs and camelCase command payloads
  into unified X21 wire maps.
  """

  alias KinetixMatching.Dispatch
  alias KinetixMatching.Dispatch.Delivery, as: Order
  alias KinetixMatching.Tracking.Telemetry
  alias KinetixMatching.Types
  alias KinetixMatchingWeb.Events.Envelope

  @spec order_payload(Order.t()) :: map()
  def order_payload(%Order{} = order) do
    %{
      id: order.id,
      orderNumber: order.order_number,
      awbNumber: order.awb_number,
      status: Atom.to_string(order.status),
      merchantPrincipalId: order.merchant_principal_id,
      customerPrincipalId: order.customer_principal_id,
      courierPrincipalId: order.courier_principal_id,
      weightKg: order.weight_kg,
      pickup: %{latitude: order.pickup_latitude, longitude: order.pickup_longitude},
      dropoff: %{latitude: order.dropoff_latitude, longitude: order.dropoff_longitude},
      pickupAddress: order.pickup_address,
      dropoffAddress: order.dropoff_address,
      merchantStoreName: order.merchant_store_name,
      recipientName: order.recipient_name,
      shippingServiceTier: order.shipping_service_tier,
      shippingFeeMinor: order.shipping_fee_minor,
      shippingFeeCurrency: order.shipping_fee_currency,
      assignedAt: Envelope.iso8601(order.assigned_at),
      deliveredAt: Envelope.iso8601(order.delivered_at),
      podPhotoUrl: Dispatch.photo_for_review(order),
      podSignature: order.pod_signature,
      eventSequence: order.event_sequence
    }
  end

  @spec position_payload(Types.principal_id(), Telemetry.t()) :: map()
  def position_payload(courier_principal_id, telemetry) do
    %{
      courierPrincipalId: courier_principal_id,
      latitude: telemetry.latitude,
      longitude: telemetry.longitude,
      bearingDeg: telemetry.bearing_deg,
      speedKmh: telemetry.speed_kmh,
      recordedAt: Envelope.iso8601(telemetry.recorded_at)
    }
  end

  @spec pod_upload_payload(map()) :: map()
  def pod_upload_payload(upload) do
    %{
      uploadUrl: upload.upload_url,
      uploadHeaders: upload.upload_headers,
      photoUrl: upload.photo_url
    }
  end

  @spec offline_outcome_payload(map()) :: map()
  def offline_outcome_payload(outcome) do
    %{
      stored: outcome.stored,
      duplicates: outcome.duplicates,
      refused:
        Enum.map(outcome.refused, fn entry ->
          %{index: entry.index, reason: Atom.to_string(entry.reason)}
        end)
    }
  end

  @spec telemetry_params(term()) :: map() | term()
  def telemetry_params(data) when is_map(data) do
    %{
      "latitude" => Map.get(data, "latitude"),
      "longitude" => Map.get(data, "longitude"),
      "speed_kmh" => Map.get(data, "speedKmh"),
      "bearing_deg" => Map.get(data, "bearingDeg"),
      "recorded_at" => Map.get(data, "recordedAt")
    }
  end

  def telemetry_params(other), do: other

  @spec delivered_params(term()) :: map()
  def delivered_params(data) when is_map(data) do
    %{
      "pod_photo_url" => Map.get(data, "podPhotoUrl"),
      "pod_signature" => Map.get(data, "podSignature")
    }
    |> Enum.reject(fn {_key, val} -> is_nil(val) end)
    |> Map.new()
  end

  def delivered_params(_other), do: %{}
end
