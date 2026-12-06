defmodule Keila.Contacts.ListsTest do
  use Keila.DataCase, async: false
  alias Keila.{Contacts, Mailings}
  alias Keila.Contacts.{Lists, LodgeProfile, CommunicationSuppression}

  setup do
    project = insert!(:project, group_id: insert!(:group).id)
    previous = Application.get_env(:keila, LodgeProfile)
    Application.put_env(:keila, LodgeProfile, project_ids: [project.id])
    on_exit(fn -> Application.put_env(:keila, LodgeProfile, previous || []) end)
    %{project: project}
  end

  test "empty lists select nobody and validate names without changing dynamic segments", %{
    project: p
  } do
    insert!(:contact, project_id: p.id)
    {:ok, list} = Lists.create(p.id, %{"name" => "  Guests  ", "filter" => %{}})
    assert list.name == "Guests"
    assert list.kind == :manual
    assert Lists.counts(list) == %{members: 0, recipients: 0}
    assert {:error, _} = Lists.create(p.id, %{"name" => "guests"})
    assert {:error, _} = Lists.create(p.id, %{"name" => "  "})
    assert {:error, _} = Lists.create(p.id, %{"name" => String.duplicate("x", 121)})
    {:ok, dynamic} = Contacts.create_segment(p.id, %{"name" => "Dynamic", "kind" => "manual"})
    assert dynamic.kind == :dynamic
    assert Lists.get(p.id, dynamic.id) == nil
    assert {:error, _} = Contacts.update_segment(list.id, %{"filter" => %{}})
    assert Lists.counts(Lists.get(p.id, list.id)).recipients == 0
  end

  test "membership operations are idempotent and preserve contacts and other lists", %{project: p} do
    a =
      insert!(:contact, project_id: p.id, data: %{"arbeitskalender" => true, "tags" => ["keep"]})

    b = insert!(:contact, project_id: p.id)
    {:ok, list} = Lists.create(p.id, %{"name" => "One"})
    {:ok, other} = Lists.create(p.id, %{"name" => "Two"})
    {:ok, list} = Lists.add(p.id, list.id, [a.id, a.id])
    {:ok, list} = Lists.add(p.id, list.id, [b.id])
    {:ok, list} = Lists.add(p.id, list.id, [a.id])
    assert Lists.counts(list) == %{members: 2, recipients: 2}
    {:ok, _} = Lists.add(p.id, other.id, [a.id])
    {:ok, list} = Lists.remove(p.id, list.id, [a.id])
    {:ok, list} = Lists.remove(p.id, list.id, [a.id])
    assert Lists.member_ids(list) == [b.id]
    assert Lists.member_ids(Lists.get(p.id, other.id)) == [a.id]
    assert Contacts.get_contact(a.id) == a
    assert Contacts.get_contact(b.id) == b
    {:ok, list} = Lists.rename(p.id, list.id, %{"name" => "Renamed", "filter" => %{}})
    assert Lists.member_ids(list) == [b.id]
    assert :ok = Contacts.delete_project_segments(p.id, [list.id])
    assert Contacts.get_contact(b.id) == b
  end

  test "cross-project and malformed selections fail atomically", %{project: p} do
    other = insert!(:project, group_id: p.group_id)
    a = insert!(:contact, project_id: p.id)
    foreign = insert!(:contact, project_id: other.id)
    {:ok, list} = Lists.create(p.id, %{"name" => "Private"})

    for selection <- [[a.id, foreign.id], ["bad-id"], [], %{"id" => a.id}] do
      assert {:error, _} = Lists.add(p.id, list.id, selection)
      assert Lists.member_ids(Lists.get(p.id, list.id)) == []
    end

    assert {:error, :not_found} = Lists.add(other.id, list.id, [foreign.id])
    assert Lists.get(other.id, list.id) == nil
    assert Lists.get(p.id, "invalid") == nil
  end

  test "blocked members remain blocked and campaign recipients contain only allowed members", %{
    project: p
  } do
    {:ok, list} = Lists.create(p.id, %{"name" => "Recipients"})
    active = insert!(:contact, project_id: p.id)
    unsubscribed = insert!(:contact, project_id: p.id, status: :unsubscribed)
    unreachable = insert!(:contact, project_id: p.id, status: :unreachable)

    blocked =
      for status <- ["ausgetreten", "blacklist"] do
        {:ok, c} =
          Contacts.create_contact(p.id, %{
            email: "#{status}@example.org",
            data: %{"logenstatus" => status}
          })

        c
      end

    # Legacy data must also remain excluded even if its native status is active.
    legacy = insert!(:contact, project_id: p.id, data: %{"logenstatus" => "Blacklist"})
    contacts = [active, unsubscribed, unreachable, legacy | blocked]
    before_blocks = Repo.all(CommunicationSuppression)
    {:ok, list} = Lists.add(p.id, list.id, Enum.map(contacts, & &1.id))
    assert Lists.counts(list) == %{members: 6, recipients: 1}

    assert Enum.map(Contacts.get_project_contacts(p.id, filter: list.filter), & &1.id) == [
             active.id
           ]

    for c <- contacts, do: assert(Contacts.get_contact(c.id) == c)
    assert Repo.all(CommunicationSuppression) == before_blocks
    sender = insert!(:mailings_sender, project_id: p.id, config: %{type: "test"})

    campaign =
      insert!(:mailings_campaign, project_id: p.id, sender_id: sender.id, segment_id: list.id)

    assert :ok = Mailings.deliver_campaign(campaign.id)
    messages = Repo.all(from m in Keila.Mailings.Message, where: m.campaign_id == ^campaign.id)
    assert Enum.map(messages, & &1.contact_id) == [active.id]
    assert {:error, :list_in_use} = Contacts.delete_project_segments(p.id, [list.id])
    assert Mailings.get_campaign(campaign.id).segment_id == list.id
    {:ok, _} = Lists.remove(p.id, list.id, Enum.map(blocked, & &1.id))
    {:ok, _} = Lists.add(p.id, list.id, Enum.map(blocked, & &1.id))
    assert Repo.all(CommunicationSuppression) == before_blocks

    for c <- blocked do
      assert {:error, :communication_blocked} =
               CommunicationSuppression.ensure_allowed(
                 Swoosh.Email.new()
                 |> Swoosh.Email.to(c.email)
               )
    end

    refute_email_sent()
  end

  test "deleted contacts disappear and reused email addresses do not inherit membership", %{
    project: p
  } do
    c = insert!(:contact, project_id: p.id)
    {:ok, list} = Lists.create(p.id, %{"name" => "Members"})
    {:ok, list} = Lists.add(p.id, list.id, [c.id])
    :ok = Contacts.delete_project_contacts(p.id, filter: %{"id" => c.id})
    {:ok, _} = Contacts.create_contact(p.id, %{email: c.email})
    assert Lists.counts(list) == %{members: 0, recipients: 0}
  end
end
