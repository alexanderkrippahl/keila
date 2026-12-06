defmodule Keila.Contacts.Lists do
  @moduledoc "Manual recipient groups backed by protected, explicit-ID segments."
  import Ecto.Query
  import Ecto.Changeset
  alias Keila.{Contacts, Repo}
  alias Keila.Contacts.{Contact, Segment}

  def all(project_id) do
    Repo.all(
      from s in Segment,
        where: s.project_id == ^project_id and s.kind == :manual,
        order_by: s.name
    )
  end

  def get(project_id, id) do
    with {:ok, id} <- normalize_id(Segment.Id, id) do
      Repo.one(
        from s in Segment,
          where: s.project_id == ^project_id and s.id == ^id and s.kind == :manual
      )
    else
      _ -> nil
    end
  end

  def create(project_id, params) do
    %Segment{project_id: project_id, kind: :manual, filter: delivery_filter([])}
    |> Segment.manual_changeset(params)
    |> Repo.insert()
  end

  def rename(project_id, id, params) do
    case get(project_id, id) do
      nil -> {:error, :not_found}
      list -> list |> Segment.manual_changeset(params) |> Repo.update()
    end
  end

  # A separate membership view includes inactive members, but the campaign filter
  # always excludes them. Missing/empty lists must never mean "all contacts".
  def member_ids(%Segment{kind: :manual, filter: %{"id" => %{"$in" => ids}}}) when is_list(ids),
    do: ids

  def member_ids(%Segment{kind: :manual}), do: []
  def membership_filter(list), do: %{"id" => %{"$in" => member_ids(list)}}

  defp delivery_filter(ids) do
    %{
      "id" => %{"$in" => ids},
      "status" => "active",
      "$not" => %{
        "$or" =>
          Enum.map(~w(ausgetreten blacklist Ausgetreten Blacklist), &%{"data.logenstatus" => &1})
      }
    }
  end

  def counts(list) do
    %{
      members:
        Contacts.get_project_contacts_count(list.project_id, filter: membership_filter(list)),
      recipients: Contacts.get_project_contacts_count(list.project_id, filter: list.filter)
    }
  end

  def add(project_id, id, contact_ids), do: change_members(project_id, id, contact_ids, :add)

  def remove(project_id, id, contact_ids),
    do: change_members(project_id, id, contact_ids, :remove)

  defp change_members(project_id, id, contact_ids, action) do
    with {:ok, id} <- normalize_id(Segment.Id, id),
         {:ok, ids} <- normalize_ids(contact_ids) do
      Repo.transaction(fn ->
        list =
          Repo.one(
            from s in Segment,
              where: s.id == ^id and s.project_id == ^project_id and s.kind == :manual,
              lock: "FOR UPDATE"
          )

        if !list, do: Repo.rollback(:not_found)

        contacts =
          Repo.all(
            from c in Contact, where: c.project_id == ^project_id and c.id in ^ids, select: c.id
          )

        if MapSet.new(contacts) != MapSet.new(ids), do: Repo.rollback(:invalid_contacts)

        # Merge against the locked, current membership to retain concurrent edits.
        existing = MapSet.new(member_ids(list))
        selected = MapSet.new(ids)

        members =
          if action == :add,
            do: MapSet.union(existing, selected),
            else: MapSet.difference(existing, selected)

        list |> change(filter: delivery_filter(Enum.sort(members))) |> Repo.update!()
      end)
    else
      _ -> {:error, :invalid_contacts}
    end
  end

  defp normalize_ids(ids) when is_list(ids) and length(ids) in 1..1000 do
    cast = Enum.map(ids, &normalize_id(Contact.Id, &1))

    if Enum.all?(cast, &match?({:ok, _}, &1)),
      do: {:ok, cast |> Enum.map(&elem(&1, 1)) |> Enum.uniq()},
      else: {:error, :invalid_contacts}
  end

  defp normalize_ids(_), do: {:error, :invalid_contacts}

  defp normalize_id(type, id) do
    with {:ok, id} <- type.cast(id), {:ok, raw} <- type.dump(id), do: type.load(raw)
  end
end
