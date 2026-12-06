defmodule KeilaWeb.ListControllerTest do
  use KeilaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Keila.Contacts.{Lists, LodgeProfile}

  setup %{conn: conn} do
    {conn, project} = with_login_and_project(conn, cloud_activate: true)
    previous = Application.get_env(:keila, LodgeProfile)
    Application.put_env(:keila, LodgeProfile, project_ids: [project.id])
    on_exit(fn -> Application.put_env(:keila, LodgeProfile, previous || []) end)
    %{conn: conn, project: project}
  end

  test "create, search, add, remove and rename through the browser routes", %{
    conn: conn,
    project: p
  } do
    html = conn |> get(Routes.list_path(conn, :index, p.id)) |> html_response(200)
    assert html =~ "Create list"
    c = insert!(:contact, project_id: p.id, first_name: "FindMe")
    hidden = insert!(:contact, project_id: p.id, first_name: "Unrelated")
    result = post(conn, Routes.list_path(conn, :create, p.id), list: %{name: "Guest list"})
    [list] = Lists.all(p.id)
    assert redirected_to(result) == Routes.list_path(conn, :show, p.id, list.id, mode: "add")

    doc =
      conn
      |> get(Routes.list_path(conn, :show, p.id, list.id, mode: "add", search: "FindMe"))
      |> html_response(200)
      |> Floki.parse_document!()

    assert Floki.attribute(doc, "input[name='selection[ids][]']", "value") == [c.id]
    refute Floki.text(doc) =~ hidden.email
    result = post(conn, Routes.list_path(conn, :add, p.id, list.id), selection: %{ids: [c.id]})
    assert redirected_to(result)
    html = conn |> get(Routes.list_path(conn, :show, p.id, list.id)) |> html_response(200)
    assert html =~ c.email
    assert html =~ "1 members"

    result =
      put(conn, Routes.list_path(conn, :rename, p.id, list.id), list: %{name: "Updated list"})

    assert redirected_to(result)
    assert Lists.get(p.id, list.id).name == "Updated list"
    result = post(conn, Routes.list_path(conn, :remove, p.id, list.id), selection: %{ids: [c.id]})
    assert redirected_to(result)
    assert Lists.counts(Lists.get(p.id, list.id)).members == 0
    assert Keila.Contacts.get_contact(c.id) == c
  end

  test "blocked members are visibly marked and list errors are recoverable", %{
    conn: conn,
    project: p
  } do
    {:ok, c} =
      Keila.Contacts.create_contact(p.id, %{
        email: "blocked@example.org",
        data: %{"logenstatus" => "blacklist"}
      })

    {:ok, list} = Lists.create(p.id, %{"name" => "Blocked members"})
    {:ok, _} = Lists.add(p.id, list.id, [c.id])
    html = conn |> get(Routes.list_path(conn, :show, p.id, list.id)) |> html_response(200)
    assert html =~ "Communication blocked"
    assert html =~ "0 active recipients"
    result = post(conn, Routes.list_path(conn, :add, p.id, list.id), selection: %{ids: []})
    assert html_response(result, 400) =~ "Nothing was changed"
    result = put(conn, Routes.list_path(conn, :rename, p.id, list.id), list: %{name: ""})
    assert html_response(result, 400) =~ "List settings"
  end

  test "list and contact selections cannot cross project boundaries", %{conn: conn, project: p} do
    {:ok, other} = Keila.Projects.create_project(conn.assigns.current_user.id, %{name: "Other"})
    foreign = insert!(:contact, project_id: other.id)
    {:ok, list} = Lists.create(p.id, %{"name" => "Private"})
    assert_error_sent 404, fn -> get(conn, Routes.list_path(conn, :show, other.id, list.id)) end
    assert_error_sent 404, fn -> get(conn, Routes.list_path(conn, :show, p.id, "invalid")) end

    result =
      post(conn, Routes.list_path(conn, :add, p.id, list.id), selection: %{ids: [foreign.id]})

    assert html_response(result, 400)
    assert Lists.counts(Lists.get(p.id, list.id)).members == 0
  end

  test "lists are selectable in campaigns and protected from the segment editor", %{
    conn: conn,
    project: p
  } do
    {:ok, list} = Lists.create(p.id, %{"name" => "Manual guests"})
    result = get(conn, Routes.segment_path(conn, :edit, p.id, list.id))
    assert redirected_to(result) == Routes.list_path(conn, :show, p.id, list.id)
    html = conn |> get(Routes.segment_path(conn, :index, p.id)) |> html_response(200)
    refute html =~ "Manual guests"
    sender = insert!(:mailings_sender, project_id: p.id, config: %{type: "test"})

    campaign =
      insert!(:mailings_campaign, project_id: p.id, sender_id: sender.id, segment_id: list.id)

    {:ok, _view, html} =
      conn |> get(Routes.campaign_path(conn, :edit, p.id, campaign.id)) |> live()

    assert html =~ "List: Manual guests"
    assert html =~ "Segment or list"
    result = delete(conn, Routes.list_path(conn, :delete, p.id, list.id))
    assert redirected_to(result) == Routes.list_path(conn, :show, p.id, list.id)
    assert Lists.get(p.id, list.id)
  end

  test "pagination keeps search and mode; deleting an unused list keeps contacts", %{
    conn: conn,
    project: p
  } do
    insert_n!(:contact, 51, fn _ -> %{project_id: p.id, first_name: "FindMe"} end)
    {:ok, list} = Lists.create(p.id, %{"name" => "Pages"})

    html =
      conn
      |> get(Routes.list_path(conn, :show, p.id, list.id, mode: "add", search: "FindMe", page: 2))
      |> html_response(200)

    doc = Floki.parse_document!(html)
    assert length(Floki.find(doc, "input[name='selection[ids][]']")) == 1
    assert html =~ "mode=add"
    assert html =~ "search=FindMe"
    result = get(conn, Routes.list_path(conn, :delete_confirmation, p.id, list.id))
    assert html_response(result, 200) =~ "Only the list will be deleted"
    result = delete(conn, Routes.list_path(conn, :delete, p.id, list.id))
    assert redirected_to(result) == Routes.list_path(conn, :index, p.id)
    assert Keila.Contacts.get_project_contacts_count(p.id) == 51
  end
end
