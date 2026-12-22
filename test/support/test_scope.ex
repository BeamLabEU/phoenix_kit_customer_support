defmodule PhoenixKitCustomerSupport.Test.Scope do
  @moduledoc """
  Test stand-in for core's `:phoenix_kit_mount_current_scope` hook: a test
  that puts `"test_user_uuid"` into the session gets a signed-in scope (and
  `phoenix_kit_current_user`) for that user; without it, an anonymous one.
  """

  import Phoenix.Component, only: [assign: 3]

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKit.Users.Auth.User

  def on_mount(:default, _params, session, socket) do
    case session["test_user_uuid"] do
      uuid when is_binary(uuid) ->
        user = %User{uuid: uuid, email: "signed-in@example.com"}

        {:cont,
         socket
         |> assign(:phoenix_kit_current_scope, %Scope{user: user, authenticated?: true})
         |> assign(:phoenix_kit_current_user, user)}

      _ ->
        {:cont, assign(socket, :phoenix_kit_current_scope, %Scope{})}
    end
  end
end
