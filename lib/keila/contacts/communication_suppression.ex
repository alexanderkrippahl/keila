defmodule Keila.Contacts.CommunicationSuppression do
  @moduledoc "Durable, address-based suppression checked at the final mail transport."
  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset
  alias Keila.Repo
  alias Keila.Contacts.{Contact, LodgeProfile}

  schema "contact_communication_suppressions" do
    field :project_id, Keila.Projects.Project.Id
    field :email, :string
    field :reason, :string
    timestamps(type: :utc_datetime)
  end

  def normalize(email), do: email |> String.trim() |> String.downcase()

  def blocked?(project_id, email) when is_binary(email) do
    email = normalize(email)
    Repo.exists?(from s in __MODULE__, where: s.project_id == ^project_id and s.email == ^email)
  end

  def blocked?(_, _), do: false

  defp lock(email) do
    # Same lock for registration, explicit release and all transports. Sorted for CC/BCC.
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "keila-communication:" <> normalize(email)
    ])
  end

  def block(project_id, email, reason) do
    lock(email)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.insert_all(
      __MODULE__,
      [
        %{
          project_id: project_id,
          email: normalize(email),
          reason: reason,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing,
      conflict_target: [:project_id, :email]
    )

    :ok
  end

  def release(project_id, email) do
    lock(email)
    email = normalize(email)

    Repo.delete_all(
      from s in __MODULE__, where: s.project_id == ^project_id and s.email == ^email
    )

    :ok
  end

  def enforce(changeset) do
    project_id = get_field(changeset, :project_id)
    email = get_field(changeset, :email)
    previous = changeset.data

    [previous.email, email]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&normalize/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(&lock/1)

    current_blocked = LodgeProfile.blocked_status?(get_field(changeset, :data))
    previous_blocked = LodgeProfile.blocked_status?(previous.data)
    inherited = is_binary(previous.email) and blocked?(project_id, previous.email)

    if current_blocked or previous_blocked or inherited do
      preserve_message_addresses(project_id, previous.id)
    end

    if previous_blocked and is_binary(previous.email),
      do: block(project_id, previous.email, "lodge_status")

    if current_blocked or previous_blocked or inherited,
      do: block(project_id, email, "lodge_status")

    if blocked?(project_id, email) do
      put_change(changeset, :status, :unsubscribed)
    else
      changeset
    end
  end

  # CSV upserts calculate their replace columns before Ecto prepare callbacks run.
  # Include the status early and carry a block across external-ID/email changes.
  def prepare_import(changeset) do
    project_id = get_field(changeset, :project_id)

    if changeset.valid? and LodgeProfile.enabled?(project_id) do
      external_id = get_field(changeset, :external_id)

      match =
        if external_id,
          do: [external_id: external_id],
          else: [email: get_field(changeset, :email)]

      previous = Repo.get_by(Contact, [{:project_id, project_id} | match]) || changeset.data
      prepared = enforce(%{changeset | data: previous})
      %{prepared | data: changeset.data}
    else
      changeset
    end
  end

  def preserve_before_delete(project_id, ids) do
    if LodgeProfile.enabled?(project_id) do
      Repo.all(from c in Contact, where: c.project_id == ^project_id and c.id in ^ids)
      |> Enum.filter(&LodgeProfile.blocked_status?(&1.data))
      |> Enum.sort_by(&normalize(&1.email))
      |> Enum.each(fn contact ->
        block(project_id, contact.email, "lodge_status")
        preserve_message_addresses(project_id, contact.id)
      end)
    end

    :ok
  end

  def ensure_allowed(emails) do
    addresses = guard_addresses(emails)
    projects = LodgeProfile.project_ids()
    stored = Repo.exists?(from s in __MODULE__, where: s.email in ^addresses)
    # Also covers existing legacy data or direct writes before a changeset has run.
    current =
      projects != [] and
        Repo.exists?(
          from c in Contact,
            where:
              c.project_id in ^projects and fragment("lower(btrim(?))", c.email) in ^addresses,
            where:
              fragment("?->>'logenstatus'", c.data) in [
                "ausgetreten",
                "blacklist",
                "Ausgetreten",
                "Blacklist"
              ]
        )

    if stored or current, do: {:error, :communication_blocked}, else: :ok
  end

  def deliver(emails, fun) do
    case Repo.transaction(fn ->
           emails |> guard_addresses() |> Enum.sort() |> Enum.each(&lock/1)
           with :ok <- ensure_allowed(emails), do: fun.()
         end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp preserve_message_addresses(_, nil), do: :ok

  defp preserve_message_addresses(project_id, contact_id) do
    Repo.all(
      from m in Keila.Mailings.Message,
        where: m.project_id == ^project_id and m.contact_id == ^contact_id,
        select: m.recipient_email,
        distinct: true
    )
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&normalize/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(&block(project_id, &1, "lodge_status"))
  end

  defp guard_addresses(emails) do
    ids =
      emails
      |> List.wrap()
      |> Enum.map(& &1.private[:keila_contact_id])
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    linked =
      if ids == [],
        do: [],
        else: Repo.all(from c in Contact, where: c.id in ^ids, select: c.email)

    Enum.uniq(addresses(emails) ++ Enum.map(linked, &normalize/1))
  end

  defp addresses(emails) do
    emails
    |> List.wrap()
    |> Enum.flat_map(fn email -> email.to ++ email.cc ++ email.bcc end)
    |> Enum.map(fn {_, email} -> normalize(email) end)
    |> Enum.uniq()
  end
end
