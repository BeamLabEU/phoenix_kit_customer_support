defmodule PhoenixKitCustomerSupport.Web.CommentAttachments do
  @moduledoc false
  # The files attached to one comment, shown under its text on the staff and
  # the customer details pages. The comment must come with
  # `attachments: :file` preloaded.

  use Phoenix.Component

  import PhoenixKitWeb.Components.Core.Icon, only: [icon: 1]

  alias PhoenixKit.Modules.Storage

  attr(:comment, :map, required: true)
  attr(:class, :string, default: nil)

  def comment_attachments(assigns) do
    assigns = assign(assigns, :attachments, loaded_attachments(assigns.comment))

    ~H"""
    <div
      :if={@attachments != []}
      class={["flex flex-wrap gap-2 mt-2", @class]}
      data-comment-attachments={@comment.uuid}
    >
      <a
        :for={attachment <- @attachments}
        href={Storage.get_public_url_by_variant(attachment.file, "original")}
        target="_blank"
        rel="noopener noreferrer"
        class="flex items-center gap-2 border border-base-300 bg-base-100 rounded-lg px-3 py-1 max-w-full"
      >
        <.icon
          name={if attachment.file.file_type == "image", do: "hero-photo", else: "hero-document"}
          class="w-4 h-4 shrink-0 text-base-content/50"
        />
        <span class="text-sm truncate">{attachment.file.original_file_name}</span>
      </a>
    </div>
    """
  end

  # Not loaded (a comment built elsewhere) shows nothing rather than crashing.
  defp loaded_attachments(%{attachments: attachments}) when is_list(attachments) do
    attachments
    |> Enum.filter(&match?(%{file: %{}}, &1))
    |> Enum.sort_by(& &1.position)
  end

  defp loaded_attachments(_comment), do: []
end
