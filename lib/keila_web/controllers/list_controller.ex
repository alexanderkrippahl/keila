defmodule KeilaWeb.ListController do
  use KeilaWeb, :controller
  alias Keila.Contacts
  alias Keila.Contacts.{Lists, Segment, LodgeProfile, CommunicationSuppression}

  plug :authorize when action not in [:index, :create]

  def index(conn, _params), do: render_index(conn, Ecto.Changeset.change(%Segment{}))

  def create(conn, params) do
    case Lists.create(conn.assigns.current_project.id, params["list"] || %{}) do
      {:ok, list} ->
        redirect(conn, to: Routes.list_path(conn, :show, list.project_id, list.id, mode: "add"))

      {:error, changeset} ->
        conn |> put_status(400) |> render_index(changeset)
    end
  end

  defp render_index(conn, changeset) do
    lists = Lists.all(conn.assigns.current_project.id)

    conn
    |> put_meta(:title, gettext("Lists"))
    |> assign(:lists, lists)
    |> assign(:counts, Map.new(lists, &{&1.id, Lists.counts(&1)}))
    |> assign(:changeset, changeset)
    |> render("index.html")
  end

  def show(conn, params) do
    list = conn.assigns.list
    mode = if params["mode"] == "add", do: "add", else: "members"

    search =
      if is_binary(params["search"]),
        do: String.slice(params["search"], 0, 200) |> String.trim(),
        else: ""

    page =
      case Integer.parse(to_string(params["page"] || "1")) do
        {n, ""} when n > 0 and n <= 100_000 -> n - 1
        _ -> 0
      end

    membership = Lists.membership_filter(list)
    membership = if mode == "add", do: %{"$not" => membership}, else: membership

    search_filter =
      if search == "",
        do: %{},
        else: %{
          "$or" => Enum.map(~w(email first_name last_name), &%{&1 => %{"$like" => "%#{search}%"}})
        }

    contacts =
      Contacts.get_project_contacts(list.project_id,
        filter: if(search == "", do: membership, else: %{"$and" => [membership, search_filter]}),
        sort: %{"email" => 1},
        paginate: [page: page, page_size: 50]
      )

    blocked_ids =
      contacts.data
      |> Enum.filter(fn c ->
        LodgeProfile.blocked_status?(c.data) or
          CommunicationSuppression.ensure_allowed(Swoosh.Email.new() |> Swoosh.Email.to(c.email)) !=
            :ok
      end)
      |> MapSet.new(& &1.id)

    conn
    |> put_meta(:title, list.name)
    |> assign(:changeset, conn.assigns[:list_changeset] || Ecto.Changeset.change(list))
    |> assign(:mode, mode)
    |> assign(:search, search)
    |> assign(:contacts, contacts)
    |> assign(:blocked_ids, blocked_ids)
    |> assign(:counts, Lists.counts(list))
    |> render("show.html")
  end

  def rename(conn, params) do
    list = conn.assigns.list

    case Lists.rename(list.project_id, list.id, params["list"] || %{}) do
      {:ok, _} ->
        redirect(conn, to: Routes.list_path(conn, :show, list.project_id, list.id))

      {:error, %Ecto.Changeset{} = changeset} ->
        conn |> put_status(400) |> assign(:list_changeset, changeset) |> show(%{})

      {:error, :not_found} ->
        raise KeilaWeb.NotFoundError
    end
  end

  def add(conn, params), do: change_members(conn, params, :add)
  def remove(conn, params), do: change_members(conn, params, :remove)

  defp change_members(conn, params, action) do
    list = conn.assigns.list
    selection = if is_map(params["selection"]), do: params["selection"], else: %{}
    result = apply(Lists, action, [list.project_id, list.id, selection["ids"] || []])

    case result do
      {:ok, _} ->
        message =
          if action == :add,
            do: gettext("Selected contacts added to the list."),
            else: gettext("Selected contacts removed from the list.")

        conn
        |> put_flash(:info, message)
        |> redirect(
          to:
            Routes.list_path(conn, :show, list.project_id, list.id,
              mode: if(action == :add, do: "add", else: "members"),
              search: selection["search"] || ""
            )
        )

      {:error, :not_found} ->
        raise KeilaWeb.NotFoundError

      {:error, _} ->
        conn
        |> put_status(400)
        |> put_flash(
          :error,
          gettext("Select existing contacts from this project. Nothing was changed.")
        )
        |> show(%{"mode" => if(action == :add, do: "add", else: "members")})
    end
  end

  def delete_confirmation(conn, _params), do: render(conn, "delete.html")

  def delete(conn, _params) do
    list = conn.assigns.list

    case Contacts.delete_project_segments(list.project_id, [list.id]) do
      :ok ->
        redirect(conn, to: Routes.list_path(conn, :index, list.project_id))

      {:error, :list_in_use} ->
        conn
        |> put_flash(:error, gettext("This list is used by a campaign and cannot be deleted."))
        |> redirect(to: Routes.list_path(conn, :show, list.project_id, list.id))
    end
  end

  defp authorize(conn, _) do
    case Lists.get(conn.assigns.current_project.id, conn.path_params["id"]) do
      nil -> raise KeilaWeb.NotFoundError
      list -> assign(conn, :list, list)
    end
  end
end
