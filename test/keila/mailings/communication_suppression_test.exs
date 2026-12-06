defmodule Keila.Mailings.CommunicationSuppressionTest do
  use Keila.DataCase, async: false
  use Oban.Testing, repo: Keila.Repo
  alias Keila.Contacts.LodgeProfile
  alias Keila.Mailings.DeliveryWorker

  setup do
    p = insert!(:project, group_id: insert!(:group).id)
    previous = Application.get_env(:keila, LodgeProfile)
    Application.put_env(:keila, LodgeProfile, project_ids: [p.id])
    on_exit(fn -> Application.put_env(:keila, LodgeProfile, previous || []) end)
    sender = insert!(:mailings_sender, project_id: p.id, config: %{type: "test"})
    %{project: p, sender: sender}
  end

  for status <- ["Ausgetreten", "Blacklist"], field <- [:to, :cc, :bcc] do
    test "blocks #{status} in #{field}, including case variants", %{project: p, sender: sender} do
      # Bypass changesets intentionally to cover legacy/imported data too.
      insert!(:contact,
        project_id: p.id,
        email: "blocked@example.org",
        data: %{"logenstatus" => unquote(status)}
      )

      email =
        Swoosh.Email.new()
        |> Swoosh.Email.to("allowed@example.org")
        |> Swoosh.Email.subject("test")

      email = apply(Swoosh.Email, unquote(field), [email, "BLOCKED@example.org"])
      assert {:error, :communication_blocked} = Keila.Mailer.deliver_with_sender(email, sender)
      refute_email_sent()
    end
  end

  test "checks queued campaign and transactional messages immediately before delivery", %{
    project: p,
    sender: sender
  } do
    c = insert!(:contact, project_id: p.id, email: "queued@example.org")

    message =
      insert!(:message,
        project_id: p.id,
        sender_id: sender.id,
        contact_id: c.id,
        recipient_email: c.email,
        status: :queued
      )

    assert {:ok, _} =
             Keila.Contacts.update_contact(c.id, %{data: %{"logenstatus" => "ausgetreten"}})

    assert {:cancel, :communication_blocked} =
             perform_job(DeliveryWorker, %{"message_id" => message.id})

    assert Repo.reload(message).status == :failed
    assert Repo.reload(c).status == :unsubscribed
    refute_email_sent()
  end

  test "system mail and bulk delivery use the same final guard", %{project: p} do
    {:ok, _} =
      Keila.Contacts.create_contact(p.id, %{
        email: "system@example.org",
        data: %{"logenstatus" => "blacklist"}
      })

    email =
      Swoosh.Email.new()
      |> Swoosh.Email.to("system@example.org")
      |> Swoosh.Email.from("sender@example.org")

    assert {:error, :communication_blocked} = Keila.Mailer.deliver(email)
    assert_raise Swoosh.DeliveryError, fn -> Keila.Mailer.deliver!(email) end
    assert {:error, :communication_blocked} = Keila.Mailer.deliver_many([email])
    refute_email_sent()
  end

  test "persisted suppression survives profile configuration being disabled", %{
    project: p,
    sender: sender
  } do
    {:ok, _} =
      Keila.Contacts.create_contact(p.id, %{
        email: "persisted@example.org",
        data: %{"logenstatus" => "blacklist"}
      })

    Application.put_env(:keila, LodgeProfile, project_ids: [])
    email = Swoosh.Email.new() |> Swoosh.Email.to("persisted@example.org")
    assert {:error, :communication_blocked} = Keila.Mailer.deliver_with_sender(email, sender)
  end

  test "allows an unblocked recipient and keeps the selected sender", %{sender: sender} do
    email =
      Swoosh.Email.new()
      |> Swoosh.Email.to("allowed@example.org")
      |> Swoosh.Email.subject("allowed")

    assert {:ok, _} = Keila.Mailer.deliver_with_sender(email, sender)
    assert_receive {:email, sent}
    assert sent.to == [{"", "allowed@example.org"}]
  end

  test "queued campaign remains blocked after the contact address changes and the contact is deleted",
       %{project: p, sender: sender} do
    c = insert!(:contact, project_id: p.id, email: "old-queued@example.org")
    campaign = insert!(:mailings_campaign, project_id: p.id, sender_id: sender.id)

    message =
      insert!(:message,
        project_id: p.id,
        sender_id: sender.id,
        campaign_id: campaign.id,
        contact_id: c.id,
        recipient_email: c.email,
        status: :queued
      )

    {:ok, _} = Keila.Contacts.update_contact(c.id, %{email: "new-queued@example.org"})
    {:ok, c} = Keila.Contacts.update_contact(c.id, %{data: %{"logenstatus" => "blacklist"}})
    Keila.Contacts.delete_project_contacts(p.id, filter: %{"id" => c.id})

    assert {:cancel, :communication_blocked} =
             perform_job(DeliveryWorker, %{"message_id" => message.id})

    assert Repo.reload(message).status == :failed
    refute_email_sent()
  end

  test "final transport also checks the current contact for a pre-rendered old address", %{
    project: p,
    sender: sender
  } do
    c =
      insert!(:contact,
        project_id: p.id,
        email: "new-address@example.org",
        data: %{"logenstatus" => "Ausgetreten"}
      )

    email =
      Swoosh.Email.new()
      |> Swoosh.Email.to("old-address@example.org")
      |> Swoosh.Email.put_private(:keila_contact_id, c.id)

    assert {:error, :communication_blocked} = Keila.Mailer.deliver_with_sender(email, sender)
    refute_email_sent()
  end
end
