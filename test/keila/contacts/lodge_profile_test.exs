defmodule Keila.Contacts.LodgeProfileTest do
  use Keila.DataCase, async: false
  alias Keila.Contacts
  alias Keila.Contacts.{LodgeProfile, CommunicationSuppression}

  setup do
    project = insert!(:project, group_id: insert!(:group).id)
    previous = Application.get_env(:keila, LodgeProfile)
    Application.put_env(:keila, LodgeProfile, project_ids: [project.id])
    on_exit(fn -> Application.put_env(:keila, LodgeProfile, previous || []) end)
    %{project: project}
  end

  test "stores all profile fields with a numeric actual degree and preserves extra data", %{
    project: p
  } do
    c = insert!(:contact, project_id: p.id, data: %{"tags" => ["keep"], "other" => 42})

    params =
      form(c, %{
        "grad" => "11",
        "logenstatus" => "bruder_extern",
        "loge" => "Sarastro",
        "anrede_normal" => "Lieber Bruder,",
        "anrede_orden" => "Würdiger Bruder!",
        "suchendenstatus" => "Aufgenommen"
      })

    assert {:ok, updated} = LodgeProfile.update_contact(p.id, c.id, params)
    assert updated.data["grad"] == 11
    assert LodgeProfile.shipping_grade(updated.data["grad"]) == 3
    assert updated.data["tags"] == ["keep"]
    assert updated.data["other"] == 42
    assert updated.data["loge"] == "Sarastro"
    assert updated.data["anrede_orden"] == "Würdiger Bruder!"
    assert updated.data["anrede_normal"] == "Lieber Bruder,"
  end

  test "calendar preference normalizes booleans and rejects ambiguous input", %{project: p} do
    for {value, expected} <- [
          {true, true},
          {"true", true},
          {false, false},
          {"false", false},
          {nil, false}
        ] do
      c = insert!(:contact, project_id: p.id)

      assert {:ok, updated} =
               Contacts.update_contact(c.id, %{data: %{"arbeitskalender" => value}})

      assert updated.data["arbeitskalender"] == expected
    end

    for value <- ["yes", "no", 1, [], %{}] do
      assert {:error, _} =
               Contacts.create_contact(p.id, %{
                 email: "invalid@example.org",
                 data: %{"arbeitskalender" => value}
               })
    end
  end

  test "calendar segment follows the checkbox without reactivating blocked contacts", %{
    project: p
  } do
    {:ok, active} =
      Contacts.create_contact(p.id, %{
        email: "active@example.org",
        data: %{"arbeitskalender" => true}
      })

    {:ok, _} =
      Contacts.create_contact(p.id, %{
        email: "no@example.org",
        data: %{"arbeitskalender" => false}
      })

    {:ok, _} = Contacts.create_contact(p.id, %{email: "missing@example.org"})
    filter = %{"status" => "active", "data.arbeitskalender" => %{"$in" => [true]}}

    for status <- ["ausgetreten", "blacklist"] do
      {:ok, blocked} =
        Contacts.create_contact(p.id, %{
          email: "#{status}@example.org",
          data: %{"logenstatus" => status}
        })

      assert {:ok, blocked} =
               LodgeProfile.update_contact(
                 p.id,
                 blocked.id,
                 form(blocked, %{"arbeitskalender" => "true"}) |> Map.put("status", "active")
               )

      assert blocked.data["arbeitskalender"] == true
      assert blocked.status == :unsubscribed
      assert CommunicationSuppression.blocked?(p.id, blocked.email)
    end

    assert Enum.map(Contacts.get_project_contacts(p.id, filter: filter), & &1.id) == [active.id]

    {:ok, _} =
      LodgeProfile.update_contact(p.id, active.id, form(active, %{"arbeitskalender" => "false"}))

    assert Contacts.get_project_contacts(p.id, filter: filter) == []
  end

  test "accepts the six display labels and rejects unsupported values", %{project: p} do
    for {label, key} <- LodgeProfile.statuses() do
      assert {:ok, c} =
               Contacts.create_contact(p.id, %{
                 email: "#{key}@example.org",
                 data: %{"logenstatus" => label}
               })

      assert c.data["logenstatus"] == key
    end

    for data <- [
          %{"logenstatus" => "invented"},
          %{"suchendenstatus" => "unknown"},
          %{"grad" => 0},
          %{"grad" => 12},
          %{"grad" => 2.5},
          %{"grad" => "2abc"}
        ] do
      assert {:error, _} =
               Contacts.create_contact(p.id, %{email: "invalid@example.org", data: data})
    end
  end

  test "supports clearing a degree without clearing the other salutation", %{project: p} do
    c =
      insert!(:contact,
        project_id: p.id,
        data: %{"grad" => 11, "anrede_normal" => "Hello", "anrede_orden" => "Order"}
      )

    assert {:ok, c} =
             LodgeProfile.update_contact(
               p.id,
               c.id,
               form(c, %{"grad" => "", "anrede_orden" => ""})
             )

    assert c.data["grad"] == nil
    assert c.data["anrede_orden"] == nil
    assert c.data["anrede_normal"] == "Hello"
    assert LodgeProfile.shipping_grade(nil) == nil
    assert LodgeProfile.shipping_grade(1) == 1
    assert LodgeProfile.shipping_grade(2) == 2
  end

  test "rejects stale forms, including concurrent changes to extra data", %{project: p} do
    c = insert!(:contact, project_id: p.id)
    params = form(c, %{"grad" => "3"})
    {:ok, _} = Contacts.update_contact(c.id, %{data: %{"new" => "keep"}})
    assert {:error, changeset} = LodgeProfile.update_contact(p.id, c.id, params)
    assert errors_on(changeset).data |> Enum.any?(&String.contains?(&1, "zwischenzeitlich"))
    assert Contacts.get_contact(c.id).data == %{"new" => "keep"}
  end

  test "profile controls cannot be overridden through the extra JSON editor", %{project: p} do
    c = insert!(:contact, project_id: p.id)

    assert {:error, _} =
             LodgeProfile.update_contact(
               p.id,
               c.id,
               Map.put(form(c, %{}), "data", ~s({"grad": 99}))
             )
  end

  for status <- ["ausgetreten", "blacklist"] do
    test "#{status} persists a block after status changes, imports and deletion", %{project: p} do
      assert {:ok, c} =
               Contacts.create_contact(p.id, %{
                 email: "blocked@example.org",
                 data: %{"logenstatus" => unquote(status), "optin" => true}
               })

      assert c.status == :unsubscribed
      assert CommunicationSuppression.blocked?(p.id, c.email)

      assert {:ok, c} =
               Contacts.update_contact(
                 c.id,
                 %{data: %{"logenstatus" => "freund_der_loge"}, status: :active},
                 update_status: true
               )

      assert c.status == :unsubscribed
      Repo.delete!(c)
      assert CommunicationSuppression.blocked?(p.id, c.email)
      assert {:ok, replacement} = Contacts.create_contact(p.id, %{email: c.email, data: %{}})
      assert replacement.status == :unsubscribed
    end
  end

  test "requires a separate explicit release and retains unrelated subscriptions", %{project: p} do
    {:ok, c} =
      Contacts.create_contact(p.id, %{
        email: "release@example.org",
        data: %{"logenstatus" => "blacklist"}
      })

    premature =
      form(c, %{"logenstatus" => "freund_der_loge"})
      |> Map.merge(%{"release_communication" => "true", "status" => "active"})

    assert {:error, _} = LodgeProfile.update_contact(p.id, c.id, premature)
    assert CommunicationSuppression.blocked?(p.id, c.email)

    assert {:ok, c} =
             LodgeProfile.update_contact(
               p.id,
               c.id,
               form(c, %{"logenstatus" => "freund_der_loge"})
             )

    assert c.status == :unsubscribed

    explicit =
      form(c, %{}) |> Map.merge(%{"release_communication" => "true", "status" => "active"})

    assert {:ok, c} = LodgeProfile.update_contact(p.id, c.id, explicit)
    assert c.status == :active
    refute CommunicationSuppression.blocked?(p.id, c.email)

    assert Enum.any?(
             Keila.Tracking.get_contact_events(c.id),
             &(&1.data["reason"] == "communication_released")
           )
  end

  test "email changes keep the old address suppressed and suppress the new address", %{project: p} do
    {:ok, c} =
      Contacts.create_contact(p.id, %{
        email: "old@example.org",
        data: %{"logenstatus" => "blacklist"}
      })

    assert {:ok, c} = Contacts.update_contact(c.id, %{email: "new@example.org"})
    assert CommunicationSuppression.blocked?(p.id, "old@example.org")
    assert CommunicationSuppression.blocked?(p.id, c.email)
  end

  test "other projects retain their existing free-form data", %{project: configured} do
    p = insert!(:project, group_id: configured.group_id)

    assert {:ok, c} =
             Contacts.create_contact(p.id, %{
               email: "other@example.org",
               data: %{"grad" => "anything", "logenstatus" => "Blacklist"}
             })

    assert c.status == :active
    refute CommunicationSuppression.blocked?(p.id, c.email)
  end

  @tag :tmp_dir
  test "CSV upsert blocks existing contacts and keeps the block on later imports", %{
    project: p,
    tmp_dir: dir
  } do
    c = insert!(:contact, project_id: p.id, email: "import@example.org", external_id: "old-id")
    path = Path.join(dir, "contacts.csv")

    csv = fn email, data ->
      [["Email", "External ID", "Data"], [email, "old-id", Jason.encode!(data)]]
      |> NimbleCSV.RFC4180.dump_to_iodata()
    end

    File.write!(path, csv.(c.email, %{"logenstatus" => "Ausgetreten", "grad" => "11"}))
    assert :ok = Contacts.import_csv(p.id, path)
    c = Contacts.get_contact(c.id)
    assert c.status == :unsubscribed
    assert c.data["grad"] == 11
    File.write!(path, csv.("replacement@example.org", %{"logenstatus" => "freund_der_loge"}))
    assert :ok = Contacts.import_csv(p.id, path)
    c = Contacts.get_contact(c.id)
    assert c.status == :unsubscribed
    assert CommunicationSuppression.blocked?(p.id, c.email)
    assert CommunicationSuppression.blocked?(p.id, "import@example.org")
  end

  test "deleting a legacy blocked contact preserves its address suppression", %{project: p} do
    c = insert!(:contact, project_id: p.id, data: %{"logenstatus" => "Ausgetreten"})
    assert :ok = Contacts.delete_project_contacts(p.id, filter: %{"id" => c.id})
    assert Contacts.get_contact(c.id) == nil
    assert CommunicationSuppression.blocked?(p.id, c.email)
  end

  test "subscription forms cannot reactivate a blocked address", %{project: p} do
    {:ok, c} =
      Contacts.create_contact(p.id, %{
        email: "subscribe@example.org",
        data: %{"logenstatus" => "blacklist"}
      })

    form = insert!(:contacts_form, project_id: p.id)
    assert {:ok, updated} = Contacts.perform_form_action(form, %{email: c.email})
    assert updated.status == :unsubscribed
    assert CommunicationSuppression.blocked?(p.id, c.email)
  end

  defp form(c, values),
    do: %{"email" => c.email, "profile_version" => LodgeProfile.fingerprint(c), "lodge" => values}
end
