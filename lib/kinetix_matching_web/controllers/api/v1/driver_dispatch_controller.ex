defmodule KinetixMatchingWeb.Api.V1.DriverDispatchController do
  @moduledoc """
  Courier-scoped view of assigned and historical deliveries.
  """

  use KinetixMatchingWeb, :controller

  alias KinetixMatching.Dispatch
  alias KinetixMatching.Dispatch.Delivery, as: Order
  alias KinetixMatching.Security.AccessClaims
  alias KinetixMatching.Tracking
  alias KinetixMatchingWeb.Events.Mapper

  @max_page_size 100

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def index(conn, params) do
    %AccessClaims{principal_id: principal_id} = conn.assigns.current_caller

    with {:ok, _standing} <- Tracking.driver_for_principal(principal_id),
         {:ok, status} <- parse_status(Map.get(params, "status", "all")),
         {:ok, size} <- parse_page_size(Map.get(params, "limit")),
         {:ok, before} <- parse_cursor(Map.get(params, "before")) do
      page =
        Dispatch.list_orders_for_driver(principal_id, status: status, limit: size, before: before)

      json(conn, %{
        data: Enum.map(page.orders, &Mapper.order_payload/1),
        nextCursor: page.next_cursor
      })
    else
      {:error, :pending_approval} ->
        refuse(
          conn,
          :forbidden,
          "pending_approval",
          "this vehicle is filed and waiting for an administrator to approve the account"
        )

      {:error, :unlinked} ->
        refuse(
          conn,
          :not_found,
          "no_driver_record",
          "this account has no vehicle in this fleet yet"
        )

      {:error, :identity_unavailable} ->
        refuse(
          conn,
          :service_unavailable,
          "identity_unavailable",
          "identity service could not be reached to verify courier standing"
        )

      {:error, reason} when is_binary(reason) ->
        conn
        |> put_status(:bad_request)
        |> json(%{error: reason})
    end
  end

  @spec refuse(Plug.Conn.t(), atom(), String.t(), String.t()) :: Plug.Conn.t()
  defp refuse(conn, status, error, message) do
    conn
    |> put_status(status)
    |> json(%{error: error, message: message})
  end

  @spec parse_status(term()) :: {:ok, Order.status() | :active | :all} | {:error, String.t()}
  defp parse_status("all"), do: {:ok, :all}
  defp parse_status("active"), do: {:ok, :active}

  defp parse_status(status) when is_binary(status) do
    case Enum.find(Order.statuses(), fn known -> Atom.to_string(known) == status end) do
      nil -> {:error, "invalid_status"}
      match -> {:ok, match}
    end
  end

  defp parse_status(_status), do: {:error, "invalid_status"}

  @spec parse_page_size(term()) :: {:ok, pos_integer() | nil} | {:error, String.t()}
  defp parse_page_size(nil), do: {:ok, nil}

  defp parse_page_size(size) do
    case parse_positive_int(size) do
      {:ok, n} when n <= @max_page_size -> {:ok, n}
      _invalid -> {:error, "invalid_limit"}
    end
  end

  @spec parse_cursor(term()) :: {:ok, pos_integer() | nil} | {:error, String.t()}
  defp parse_cursor(nil), do: {:ok, nil}

  defp parse_cursor(cursor) do
    case parse_positive_int(cursor) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, "invalid_cursor"}
    end
  end

  @spec parse_positive_int(term()) :: {:ok, pos_integer()} | :error
  defp parse_positive_int(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp parse_positive_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> {:ok, n}
      _invalid -> :error
    end
  end

  defp parse_positive_int(_value), do: :error
end
