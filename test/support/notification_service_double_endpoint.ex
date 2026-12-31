defmodule KinetixMatching.NotificationServiceDoubleEndpoint do
  @moduledoc """
  Serves `KinetixMatching.NotificationServiceDouble`.
  """

  use GRPC.Endpoint

  run(KinetixMatching.NotificationServiceDouble)
end
