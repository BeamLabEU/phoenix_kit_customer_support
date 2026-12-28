defmodule PhoenixKitCustomerSupport.Ticket do
  @moduledoc """
  Schema for support tickets.

  Represents a customer support request with status workflow, assignment,
  and comment threads including internal notes.

  ## Status Flow

  - `open` - New ticket, awaiting assignment or response
  - `in_progress` - Being worked on by support staff
  - `resolved` - Issue resolved, awaiting confirmation
  - `closed` - Ticket closed (resolved or abandoned)

  ## Transitions

  - open -> in_progress (when assigned or work begins)
  - open -> resolved (direct resolution)
  - open -> closed (close without resolution)
  - in_progress -> resolved
  - in_progress -> open (return/unassign)
  - in_progress -> closed
  - resolved -> closed (auto or manual)
  - resolved -> open (reopen by customer)
  - closed -> open (reopen, if allowed)

  ## Fields

  - `user_uuid` - Customer who created the ticket
  - `assigned_to_uuid` - Support staff handling the ticket
  - `title` - Brief description of the issue
  - `description` - Full details of the issue
  - `status` - open/in_progress/resolved/closed
  - `slug` - URL-friendly identifier
  - `comment_count` - Denormalized counter
  - `metadata` - Flexible JSONB for future extensions
  - `resolved_at` - When ticket was resolved
  - `closed_at` - When ticket was closed

  ## Examples

      # New ticket
      %Ticket{
        uuid: "018e3c4a-9f6b-7890-abcd-ef1234567890",
        user_uuid: "018e3c4a-1111-7890-abcd-ef1234567890",
        assigned_to_uuid: nil,
        title: "Cannot login to my account",
        description: "I get an error when trying to login...",
        status: "open",
        slug: "cannot-login-to-my-account",
        comment_count: 0
      }

      # Ticket being worked on
      %Ticket{
        user_uuid: "018e3c4a-1111-7890-abcd-ef1234567890",
        assigned_to_uuid: "018e3c4a-2222-7890-abcd-ef1234567890",
        title: "Payment failed",
        description: "...",
        status: "in_progress",
        comment_count: 3
      }

      # Resolved ticket
      %Ticket{
        user_uuid: "018e3c4a-1111-7890-abcd-ef1234567890",
        assigned_to_uuid: "018e3c4a-2222-7890-abcd-ef1234567890",
        status: "resolved",
        resolved_at: ~U[2025-01-15 14:30:00Z]
      }
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix
  import Ecto.Changeset

  alias PhoenixKit.Utils.Slug

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  @statuses ["open", "in_progress", "resolved", "closed"]

  # The single source for every varchar width this schema's changeset
  # validates and `PhoenixKitCustomerSupport.Migrations`' V1 DDL interpolates
  # — never a second hard-coded number in the migration.
  @max_description_length 10_000

  @column_widths %{
    title: 255,
    status: 255,
    slug: 255,
    guest_name: 255,
    guest_email: 255
  }

  @type t :: %__MODULE__{
          uuid: UUIDv7.t() | nil,
          user_uuid: UUIDv7.t() | nil,
          assigned_to_uuid: UUIDv7.t() | nil,
          title: String.t(),
          description: String.t(),
          status: String.t(),
          slug: String.t(),
          comment_count: integer(),
          metadata: map(),
          resolved_at: DateTime.t() | nil,
          closed_at: DateTime.t() | nil,
          guest_name: String.t() | nil,
          guest_email: String.t() | nil,
          guest_verified_at: DateTime.t() | nil,
          user: PhoenixKit.Users.Auth.User.t() | Ecto.Association.NotLoaded.t(),
          assigned_to: PhoenixKit.Users.Auth.User.t() | Ecto.Association.NotLoaded.t() | nil,
          comments:
            [PhoenixKitCustomerSupport.TicketComment.t()]
            | Ecto.Association.NotLoaded.t(),
          attachments:
            [PhoenixKitCustomerSupport.TicketAttachment.t()]
            | Ecto.Association.NotLoaded.t(),
          status_history:
            [PhoenixKitCustomerSupport.TicketStatusHistory.t()]
            | Ecto.Association.NotLoaded.t(),
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "phoenix_kit_tickets" do
    field :title, :string
    field :description, :string
    field :status, :string, default: "open"
    field :slug, :string
    field :comment_count, :integer, default: 0
    field :metadata, :map, default: %{}
    field :resolved_at, :utc_datetime
    field :closed_at, :utc_datetime

    # Anonymous (guest) requests, V2: `user_uuid` is nil and the requester
    # is identified by name + email. `guest_verified_at` is set the first
    # time the emailed link is opened; until then the ticket is hidden from
    # staff lists (`PhoenixKitCustomerSupport.GuestRequests`).
    field :guest_name, :string
    field :guest_email, :string
    field :guest_verified_at, :utc_datetime

    belongs_to :user, PhoenixKit.Users.Auth.User,
      foreign_key: :user_uuid,
      references: :uuid,
      type: UUIDv7

    belongs_to :assigned_to, PhoenixKit.Users.Auth.User,
      foreign_key: :assigned_to_uuid,
      references: :uuid,
      type: UUIDv7

    has_many :comments, PhoenixKitCustomerSupport.TicketComment, foreign_key: :ticket_uuid

    has_many :attachments, PhoenixKitCustomerSupport.TicketAttachment, foreign_key: :ticket_uuid

    has_many :status_history, PhoenixKitCustomerSupport.TicketStatusHistory,
      foreign_key: :ticket_uuid

    timestamps(type: :utc_datetime)
  end

  @doc """
  The varchar widths for this schema's columns — the single shape authority
  `PhoenixKitCustomerSupport.Migrations`' V1 DDL interpolates, so the
  changeset validation and the migration can never independently disagree on
  a number.
  """
  @spec column_widths() :: %{atom() => pos_integer()}
  def column_widths, do: @column_widths

  @doc """
  Changeset for creating or updating a ticket.

  ## Required Fields

  - `user_uuid` - Customer who created the ticket
  - `title` - Brief description
  - `description` - Full details
  - `status` - Must be: "open", "in_progress", "resolved", or "closed"

  ## Validation Rules

  - Title max 255 characters
  - Status must be valid
  - Slug auto-generated from title if not provided; an existing slug is kept
  """
  def changeset(ticket, attrs) do
    ticket
    |> cast(attrs, [
      :user_uuid,
      :assigned_to_uuid,
      :title,
      :description,
      :status,
      :slug,
      :metadata,
      :resolved_at,
      :closed_at
    ])
    |> validate_required(required_fields(ticket))
    |> validate_inclusion(:status, @statuses)
    |> validate_length(:title, max: @column_widths.title)
    # Bounded like a guest request's and a comment's; only a changed
    # description is checked, so a longer stored one still saves.
    |> validate_length(:description, max: @max_description_length)
    # Keep an existing slug (status/title edits must not move the URL);
    # romanize a new one; suffix -2, -3 … against the unique index V168 added.
    # Must run before validate_required(:slug) so a create without an explicit
    # slug is not rejected before generation can supply one.
    |> Slug.put_slug(:title, max_length: @column_widths.slug)
    |> validate_required([:slug])
    |> validate_length(:slug, max: @column_widths.slug)
    # Named: the constraints predate Ecto's default naming for these columns.
    |> foreign_key_constraint(:user_uuid, name: :fk_tickets_user_uuid)
    |> foreign_key_constraint(:assigned_to_uuid, name: :fk_tickets_assigned_to_uuid)
    |> unique_constraint(:slug)
  end

  @doc """
  Changeset for an anonymous (guest) request: no `user_uuid`, a required
  `guest_name` and a valid `guest_email` (trimmed, lower-cased). Title,
  description, status and slug follow `changeset/2`'s rules.
  """
  def guest_changeset(ticket, attrs) do
    ticket
    |> cast(attrs, [:guest_name, :guest_email, :title, :description, :status, :slug, :metadata])
    |> update_change(:guest_name, &String.trim/1)
    |> update_change(:guest_email, &(&1 |> String.trim() |> String.downcase()))
    |> validate_required([:guest_name, :guest_email, :title, :description, :status])
    |> validate_length(:guest_name, max: @column_widths.guest_name)
    |> validate_length(:guest_email, max: @column_widths.guest_email)
    |> validate_format(:guest_email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/)
    |> validate_inclusion(:status, @statuses)
    |> validate_length(:title, max: @column_widths.title)
    # An anonymous visitor fills it: bounded like a comment.
    |> validate_length(:description, max: @max_description_length)
    |> Slug.put_slug(:title, max_length: @column_widths.slug)
    |> validate_required([:slug])
    |> validate_length(:slug, max: @column_widths.slug)
    |> unique_constraint(:slug)
  end

  # Only a new account ticket requires a user. A guest request has none, and
  # a stored ticket loses its user when the account is deleted (the foreign
  # key sets `user_uuid` to NULL); staff edits of both (status, assignment,
  # title) still go through `changeset/2`.
  defp required_fields(%__MODULE__{__meta__: %{state: :built}} = ticket) do
    if guest?(ticket),
      do: [:title, :description, :status],
      else: [:user_uuid, :title, :description, :status]
  end

  defp required_fields(_stored_ticket), do: [:title, :description, :status]

  @doc "Whether the ticket was filed by a guest (no account)."
  def guest?(%__MODULE__{user_uuid: nil, guest_email: email}) when is_binary(email), do: true
  def guest?(_), do: false

  @doc """
  Returns list of valid statuses.
  """
  def statuses, do: @statuses

  @doc """
  Check if ticket is open.
  """
  def open?(%__MODULE__{status: "open"}), do: true
  def open?(_), do: false

  @doc """
  Check if ticket is in progress.
  """
  def in_progress?(%__MODULE__{status: "in_progress"}), do: true
  def in_progress?(_), do: false

  @doc """
  Check if ticket is resolved.
  """
  def resolved?(%__MODULE__{status: "resolved"}), do: true
  def resolved?(_), do: false

  @doc """
  Check if ticket is closed.
  """
  def closed?(%__MODULE__{status: "closed"}), do: true
  def closed?(_), do: false

  @doc """
  Check if ticket is assigned to someone.
  """
  def assigned?(%__MODULE__{assigned_to_uuid: nil}), do: false
  def assigned?(%__MODULE__{}), do: true

  @doc """
  Check if ticket can receive comments (not closed).
  """
  def can_comment?(%__MODULE__{status: "closed"}), do: false
  def can_comment?(%__MODULE__{}), do: true

  @doc """
  Valid transitions from current status.
  """
  def valid_transitions("open"), do: ["in_progress", "resolved", "closed"]
  def valid_transitions("in_progress"), do: ["open", "resolved", "closed"]
  def valid_transitions("resolved"), do: ["open", "closed"]
  def valid_transitions("closed"), do: ["open"]
  def valid_transitions(_), do: []

  @doc """
  Check if transition from current to new status is valid.
  """
  def valid_transition?(current_status, new_status) do
    new_status in valid_transitions(current_status)
  end
end
