defmodule KeilaWeb.ContactLodgeProfileTest do
  use KeilaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Keila.Contacts.LodgeProfile

  setup %{conn: conn} do
    {conn, project} = with_login_and_project(conn, cloud_activate: true)
    previous = Application.get_env(:keila, LodgeProfile)
    Application.put_env(:keila, LodgeProfile, project_ids: [project.id])
    Application.put_env(:swoosh, :shared_test_process, self())

    on_exit(fn ->
      Application.put_env(:keila, LodgeProfile, previous || [])
      Application.delete_env(:swoosh, :shared_test_process)
    end)

    %{conn: conn, project: project}
  end

  test "new and edit forms expose all profile fields, with separate extra JSON", %{
    conn: conn,
    project: p
  } do
    html = conn |> get(Routes.contact_path(conn, :new, p.id)) |> html_response(200)
    for key <- LodgeProfile.keys(), do: assert(html =~ "contact[lodge][#{key}]")
    assert Floki.find(Floki.parse_document!(html), "#lodge-arbeitskalender[checked]") == []
    c = insert!(:contact, project_id: p.id, data: %{"grad" => 11, "tags" => ["keep"]})
    html = conn |> get(Routes.contact_path(conn, :edit, p.id, c.id)) |> html_response(200)
    doc = Floki.parse_document!(html)
    assert Floki.find(doc, "#lodge-shipping-grade") |> Floki.text() |> String.trim() == "3"
    json_text = doc |> Floki.find("textarea[name='contact[data]']") |> Floki.text()
    assert json_text =~ "tags"
    refute json_text =~ "grad"
  end

  test "calendar checkbox can be enabled and disabled without losing other contact data", %{
    conn: conn,
    project: p
  } do
    c = insert!(:contact, project_id: p.id, data: %{"gaeste_inaktiv" => true, "grad" => 3})

    for selected <- [true, false] do
      c = Keila.Contacts.get_contact(c.id)
      # Use the same duplicate-name encoding as the hidden input plus checkbox.
      body = "contact[lodge][arbeitskalender]=false"
      body = if selected, do: body <> "&contact[lodge][arbeitskalender]=true", else: body
      params = Plug.Conn.Query.decode(body)["contact"]

      params =
        Map.merge(params, %{"email" => c.email, "profile_version" => LodgeProfile.fingerprint(c)})

      result = put(conn, Routes.contact_path(conn, :post_edit, p.id, c.id), contact: params)
      assert redirected_to(result) == Routes.contact_path(conn, :index, p.id)
      saved = Keila.Contacts.get_contact(c.id)
      assert saved.data == %{"gaeste_inaktiv" => true, "grad" => 3, "arbeitskalender" => selected}

      doc =
        conn
        |> get(Routes.contact_path(conn, :edit, p.id, c.id))
        |> html_response(200)
        |> Floki.parse_document!()

      assert Floki.find(doc, "#lodge-arbeitskalender[checked]") != [] == selected

      assert Floki.attribute(
               doc,
               "input[type=hidden][name='contact[lodge][arbeitskalender]']",
               "value"
             ) == ["false"]

      refute doc |> Floki.find("textarea[name='contact[data]']") |> Floki.text() =~
               "arbeitskalender"
    end

    result =
      post(conn, Routes.contact_path(conn, :post_new, p.id),
        contact: %{"email" => "invalid", "lodge" => %{"arbeitskalender" => "true"}}
      )

    doc = result |> html_response(400) |> Floki.parse_document!()
    assert Floki.find(doc, "#lodge-arbeitskalender[checked]") != []
  end

  test "saves validated lodge fields and preserves unknown data", %{conn: conn, project: p} do
    c = insert!(:contact, project_id: p.id, data: %{"tags" => ["keep"]})

    params = %{
      "email" => c.email,
      "profile_version" => LodgeProfile.fingerprint(c),
      "lodge" => %{"grad" => "11", "logenstatus" => "bruder_extern", "loge" => "Sarastro"},
      "data" => "{}"
    }

    result = put(conn, Routes.contact_path(conn, :post_edit, p.id, c.id), contact: params)
    assert redirected_to(result) == Routes.contact_path(conn, :index, p.id)

    assert Keila.Contacts.get_contact(c.id).data == %{
             "tags" => ["keep"],
             "grad" => 11,
             "logenstatus" => "bruder_extern",
             "loge" => "Sarastro"
           }

    stale = put(conn, Routes.contact_path(conn, :post_edit, p.id, c.id), contact: params)
    assert html_response(stale, 400) =~ "zwischenzeitlich"
  end

  test "invalid JSON and invalid degree remain visible for correction", %{conn: conn, project: p} do
    for extra <- ["not-json", "{}"] do
      result =
        post(conn, Routes.contact_path(conn, :post_new, p.id),
          contact: %{
            "email" => "new@example.org",
            "lodge" => %{"grad" => "12", "anrede_normal" => "Keep me"},
            "data" => extra
          }
        )

      html = html_response(result, 400)
      assert html =~ "Keep me"
      assert html =~ ~s(value="12")
      assert Keila.Contacts.get_project_contact_by_email(p.id, "new@example.org") == nil
    end
  end

  test "blocked contacts show the release workflow and cannot be reactivated by normal status", %{
    conn: conn,
    project: p
  } do
    {:ok, c} =
      Keila.Contacts.create_contact(p.id, %{
        email: "blocked@example.org",
        data: %{"logenstatus" => "ausgetreten"}
      })

    html = conn |> get(Routes.contact_path(conn, :edit, p.id, c.id)) |> html_response(200)
    assert html =~ "communication-blocked"
    refute html =~ "contact[release_communication]"

    {:ok, c} =
      LodgeProfile.update_contact(p.id, c.id, %{
        "email" => c.email,
        "profile_version" => LodgeProfile.fingerprint(c),
        "status" => "active",
        "lodge" => %{"logenstatus" => "freund_der_loge"}
      })

    assert c.status == :unsubscribed
    html = conn |> get(Routes.contact_path(conn, :edit, p.id, c.id)) |> html_response(200)
    assert html =~ "contact[release_communication]"
  end

  test "profile does not appear in other projects and cross-project edits stay forbidden", %{
    conn: conn,
    project: p
  } do
    {:ok, other} = Keila.Projects.create_project(conn.assigns.current_user.id, %{name: "Other"})
    c = insert!(:contact, project_id: other.id)
    html = conn |> get(Routes.contact_path(conn, :edit, other.id, c.id)) |> html_response(200)
    refute html =~ "id=\"lodge-profile\""
    assert_error_sent 404, fn -> get(conn, Routes.contact_path(conn, :edit, p.id, c.id)) end
  end

  test "preview rejects all recipients if one address is blocked", %{conn: conn, project: p} do
    {:ok, _} =
      Keila.Contacts.create_contact(p.id, %{
        email: "blocked@example.org",
        data: %{"logenstatus" => "blacklist"}
      })

    sender = insert!(:mailings_sender, project_id: p.id, config: %{type: "test"})

    campaign =
      insert!(:mailings_campaign,
        project_id: p.id,
        sender_id: sender.id,
        text_body: "Hello",
        settings: %{type: :text}
      )

    {:ok, view, _} = conn |> get(Routes.campaign_path(conn, :edit, p.id, campaign.id)) |> live()

    html =
      view
      |> form("[phx-submit=send-preview]", emails: "allowed@example.org,blocked@example.org")
      |> render_submit()

    assert html =~ "A recipient is blocked from communication"
    refute_email_sent()
  end
end
