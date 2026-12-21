defmodule KinetixMatching.Dispatch.ShadowSnapshot do
  @moduledoc """
  Captures a read-only, anonymized snapshot of active dispatch orders and online couriers
  for Quantum QAOA shadow benchmarking without exposing PII or exact street coordinates.
  """

  import Ecto.Query

  alias KinetixMatching.Dispatch.Delivery
  alias KinetixMatching.Repo
  alias KinetixMatching.Tracking
  alias KinetixMatching.Tracking.DriverState

  @default_limit 3
  @min_limit 2
  @max_limit 4
  @coord_decimals 3
  @active_statuses [:pending, :assigned]

  @type anonymized_order :: %{
          order_index: non_neg_integer(),
          weight_kg: float(),
          pickup_lat: float(),
          pickup_lon: float()
        }

  @type anonymized_courier :: %{
          courier_index: non_neg_integer(),
          capacity_kg: float(),
          current_lat: float(),
          current_lon: float()
        }

  @type snapshot :: %{
          orders: [anonymized_order()],
          couriers: [anonymized_courier()],
          total_pending_orders: non_neg_integer(),
          total_online_couriers: non_neg_integer(),
          captured_at: DateTime.t()
        }

  @spec capture(integer(), integer()) :: snapshot()
  def capture(max_orders \\ @default_limit, max_couriers \\ @default_limit) do
    order_limit = clamp_limit(max_orders)
    courier_limit = clamp_limit(max_couriers)

    total_orders =
      Delivery
      |> where([d], d.status in @active_statuses)
      |> Repo.aggregate(:count, :id)

    orders =
      Delivery
      |> where([d], d.status in @active_statuses)
      |> order_by([d], asc: d.inserted_at, asc: d.id)
      |> limit(^order_limit)
      |> Repo.all()
      |> Enum.with_index()
      |> Enum.map(fn {delivery, idx} ->
        %{
          order_index: idx,
          weight_kg: normalize_weight(delivery.weight_kg),
          pickup_lat: round_coord(delivery.pickup_latitude),
          pickup_lon: round_coord(delivery.pickup_longitude)
        }
      end)

    online_drivers =
      Tracking.list_tracked()
      |> Enum.filter(&eligible_courier?/1)
      |> Enum.sort_by(& &1.courier_principal_id)

    couriers =
      online_drivers
      |> Enum.take(courier_limit)
      |> Enum.with_index()
      |> Enum.map(fn {%DriverState{coordinates: {lat, lon}, capacity_kg: cap}, idx} ->
        %{
          courier_index: idx,
          capacity_kg: normalize_capacity(cap),
          current_lat: round_coord(lat),
          current_lon: round_coord(lon)
        }
      end)

    %{
      orders: orders,
      couriers: couriers,
      total_pending_orders: total_orders,
      total_online_couriers: length(online_drivers),
      captured_at: DateTime.utc_now()
    }
  end

  @spec clamp_limit(integer()) :: pos_integer()
  defp clamp_limit(value) when not is_integer(value) or value <= 0, do: @default_limit
  defp clamp_limit(value) when value < @min_limit, do: @min_limit
  defp clamp_limit(value) when value > @max_limit, do: @max_limit
  defp clamp_limit(value), do: value

  @spec eligible_courier?(DriverState.t()) :: boolean()
  defp eligible_courier?(%DriverState{status: :online, coordinates: {lat, lon}})
       when is_number(lat) and is_number(lon),
       do: true

  defp eligible_courier?(_state), do: false

  @spec normalize_weight(integer() | nil) :: float()
  defp normalize_weight(weight) when is_integer(weight) and weight > 0, do: weight * 1.0
  defp normalize_weight(_weight), do: 1.0

  @spec normalize_capacity(integer() | nil) :: float()
  defp normalize_capacity(capacity) when is_integer(capacity) and capacity > 0,
    do: capacity * 1.0

  defp normalize_capacity(_capacity), do: 20.0

  @spec round_coord(number() | nil) :: float()
  defp round_coord(value) when is_number(value), do: Float.round(value * 1.0, @coord_decimals)
  defp round_coord(_value), do: 0.0
end
