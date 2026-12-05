defmodule Keila.Mailings.AttachmentsTest do
  use Keila.DataCase, async: false
  alias Keila.Mailings.{Attachments, CampaignAttachment}
  alias Keila.Mailings
  @moduletag :tmp_dir
  @pdf "%PDF-1.7\n%%EOF\n"

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:keila, Attachments)
    dir = Path.join(tmp_dir, "private")
    Application.put_env(:keila, Attachments, dir: dir)
    on_exit(fn -> Application.put_env(:keila, Attachments, previous) end)
    path = Path.join(tmp_dir, "source.pdf")
    File.write!(path, @pdf)
    group = insert!(:group)
    project = insert!(:project, group_id: group.id)
    campaign = insert!(:mailings_campaign, project_id: project.id)
    %{campaign: campaign, project: project, path: path, dir: dir}
  end

  test "stores a PDF privately with sanitized metadata and a UUID key", ctx do
    assert {:ok, attachment} =
             Attachments.add_attachment(
               ctx.campaign.id,
               ctx.path,
               "C:\\private\\../Agenda\r\n.pdf"
             )

    assert attachment.filename == "Agenda.pdf"
    assert attachment.content_type == "application/pdf"
    assert attachment.size == byte_size(@pdf)
    assert attachment.sha256 == :crypto.hash(:sha256, @pdf) |> Base.encode16(case: :lower)
    assert attachment.position == 0
    assert {:ok, _} = Ecto.UUID.cast(Path.rootname(attachment.storage_key))
    assert String.ends_with?(attachment.storage_key, ".pdf")
    stored = Path.join(ctx.dir, attachment.storage_key)
    assert File.read!(stored) == @pdf
    assert Bitwise.band(File.stat!(stored).mode, 0o777) == 0o600
    assert Attachments.list_attachments(ctx.campaign.id) == [attachment]
  end

  test "requires both a PDF extension and PDF magic bytes", ctx do
    assert {:error, :invalid_type} =
             Attachments.add_attachment(ctx.campaign.id, ctx.path, "a.txt")

    File.write!(ctx.path, "not a PDF")

    assert {:error, :invalid_type} =
             Attachments.add_attachment(ctx.campaign.id, ctx.path, "a.pdf")

    assert Attachments.list_attachments(ctx.campaign.id) == []
    refute File.exists?(ctx.dir)
  end

  test "rejects a file larger than 5 MB", ctx do
    File.write!(ctx.path, "%PDF-" <> :binary.copy("x", 5_000_000 - 4))

    assert {:error, :file_too_large} =
             Attachments.add_attachment(ctx.campaign.id, ctx.path, "a.pdf")
  end

  test "allows exactly 10 MB in total and rejects more", ctx do
    File.write!(ctx.path, "%PDF-" <> :binary.copy("x", 5_000_000 - 5))
    assert {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    assert {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "two.pdf")
    File.write!(ctx.path, @pdf)

    assert {:error, :total_too_large} =
             Attachments.add_attachment(ctx.campaign.id, ctx.path, "three.pdf")

    assert length(Attachments.list_attachments(ctx.campaign.id)) == 2
  end

  test "allows five files and rejects the sixth", ctx do
    for i <- 1..5 do
      assert {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "#{i}.pdf")
    end

    assert {:error, :too_many_files} =
             Attachments.add_attachment(ctx.campaign.id, ctx.path, "six.pdf")

    assert length(File.ls!(ctx.dir)) == 5
  end

  test "honors configured limits and allowed types", ctx do
    Application.put_env(:keila, Attachments, dir: ctx.dir, max_count: 1)
    assert {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.PDF")

    assert {:error, :too_many_files} =
             Attachments.add_attachment(ctx.campaign.id, ctx.path, "two.pdf")

    Application.put_env(:keila, Attachments, dir: ctx.dir, allowed_types: [])

    assert {:error, :invalid_type} =
             Attachments.add_attachment(ctx.campaign.id, ctx.path, "three.pdf")
  end

  for field <- [:sent_at, :scheduled_for] do
    test "rejects adding and removing when #{field} is set", ctx do
      assert {:ok, attachment} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
      ctx.campaign |> change(%{unquote(field) => DateTime.utc_now(:second)}) |> Repo.update!()

      assert {:error, :campaign_locked} =
               Attachments.add_attachment(ctx.campaign.id, ctx.path, "two.pdf")

      assert {:error, :campaign_locked} =
               Attachments.remove_attachment(ctx.campaign.id, attachment.id)

      assert File.exists?(Path.join(ctx.dir, attachment.storage_key))
    end
  end

  test "cannot remove an attachment from another campaign", ctx do
    other = insert!(:mailings_campaign, project_id: ctx.project.id)
    {:ok, attachment} = Attachments.add_attachment(other.id, ctx.path, "one.pdf")
    assert {:error, :not_found} = Attachments.remove_attachment(ctx.campaign.id, attachment.id)
    assert Repo.get(CampaignAttachment, attachment.id)
  end

  test "removes a file and preserves ordering when new files are added", ctx do
    {:ok, first} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    {:ok, second} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "two.pdf")
    assert :ok = Attachments.remove_attachment(ctx.campaign.id, first.id)
    refute File.exists?(Path.join(ctx.dir, first.storage_key))
    refute Repo.get(CampaignAttachment, first.id)
    {:ok, third} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "three.pdf")
    assert Attachments.list_attachments(ctx.campaign.id) == [second, third]
  end

  test "loads every MIME attachment with its original filename and type", ctx do
    for name <- ["one.pdf", "two.pdf"],
        do: Attachments.add_attachment(ctx.campaign.id, ctx.path, name)

    assert {:ok, email} = Attachments.put_attachments(Swoosh.Email.new(), ctx.campaign.id)
    assert Enum.map(email.attachments, & &1.filename) == ["one.pdf", "two.pdf"]

    assert Enum.all?(
             email.attachments,
             &(&1.content_type == "application/pdf" and &1.data == @pdf)
           )

    assert Enum.all?(email.attachments, &(&1.type == :attachment))
  end

  test "fails closed if a file is missing or its content changes", ctx do
    {:ok, attachment} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    stored = Path.join(ctx.dir, attachment.storage_key)
    File.write!(stored, String.replace(@pdf, "1.7", "1.6"))

    assert {:error, {:attachment_unavailable, _, :integrity_check_failed}} =
             Attachments.put_attachments(Swoosh.Email.new(), ctx.campaign.id)

    File.rm!(stored)

    assert {:error, {:attachment_unavailable, _, :enoent}} =
             Attachments.put_attachments(Swoosh.Email.new(), ctx.campaign.id)
  end

  test "copies files under independent storage keys", ctx do
    {:ok, source} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    target = insert!(:mailings_campaign, project_id: ctx.project.id)
    assert {:ok, [copy]} = Attachments.copy_attachments(ctx.campaign.id, target.id)
    assert copy.filename == source.filename
    assert copy.sha256 == source.sha256
    refute copy.storage_key == source.storage_key
    assert :ok = Attachments.remove_attachment(ctx.campaign.id, source.id)
    assert File.read!(Path.join(ctx.dir, copy.storage_key)) == @pdf
  end

  test "a failed copy rolls back rows and files already copied", ctx do
    {:ok, _first} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    {:ok, second} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "two.pdf")
    File.rm!(Path.join(ctx.dir, second.storage_key))
    target = insert!(:mailings_campaign, project_id: ctx.project.id)
    assert {:error, :enoent} = Attachments.copy_attachments(ctx.campaign.id, target.id)
    assert Attachments.list_attachments(target.id) == []
    assert length(File.ls!(ctx.dir)) == 1
  end

  test "compensates file creation and removal when an outer transaction rolls back", ctx do
    assert {:error, :rollback} =
             Attachments.transaction(fn ->
               {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
               Repo.rollback(:rollback)
             end)

    assert File.ls!(ctx.dir) == []
    assert Attachments.list_attachments(ctx.campaign.id) == []

    {:ok, attachment} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")

    assert {:error, :rollback} =
             Attachments.transaction(fn ->
               :ok = Attachments.remove_attachment(ctx.campaign.id, attachment.id)
               Repo.rollback(:rollback)
             end)

    assert File.read!(Path.join(ctx.dir, attachment.storage_key)) == @pdf
    assert Repo.get(CampaignAttachment, attachment.id)
  end

  test "cloning a sent campaign copies its attachments and deletion leaves the clone intact",
       ctx do
    {:ok, source} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    ctx.campaign |> change(sent_at: DateTime.utc_now(:second)) |> Repo.update!()
    assert {:ok, clone} = Mailings.clone_campaign(ctx.campaign.id, %{"subject" => "Clone"})
    assert clone.subject == "Clone"
    assert is_nil(clone.sent_at)
    assert [copy] = Attachments.list_attachments(clone.id)
    refute copy.storage_key == source.storage_key
    assert :ok = Mailings.delete_campaign(ctx.campaign.id)
    refute Repo.get(CampaignAttachment, source.id)
    refute File.exists?(Path.join(ctx.dir, source.storage_key))
    assert File.read!(Path.join(ctx.dir, copy.storage_key)) == @pdf
    assert :ok = Mailings.delete_campaign(ctx.campaign.id)
  end

  test "cloning with a missing file leaves no incomplete campaign", ctx do
    {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    {:ok, second} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "two.pdf")
    File.rm!(Path.join(ctx.dir, second.storage_key))

    ExUnit.CaptureLog.capture_log(fn ->
      assert {:error, %Ecto.Changeset{} = changeset} = Mailings.clone_campaign(ctx.campaign.id)
      assert changeset.errors[:base]
    end)

    assert [campaign] = Mailings.get_project_campaigns(ctx.project.id)
    assert campaign.id == ctx.campaign.id
    assert length(File.ls!(ctx.dir)) == 1
  end

  test "bulk deletion only removes attachments belonging to the selected project", ctx do
    other_project = insert!(:project, group_id: ctx.project.group_id)
    other = insert!(:mailings_campaign, project_id: other_project.id)
    {:ok, first} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    {:ok, second} = Attachments.add_attachment(other.id, ctx.path, "two.pdf")
    assert :ok = Mailings.delete_project_campaigns(ctx.project.id, [ctx.campaign.id, other.id])
    refute Repo.get(CampaignAttachment, first.id)
    refute File.exists?(Path.join(ctx.dir, first.storage_key))
    assert Repo.get(CampaignAttachment, second.id)
    assert File.exists?(Path.join(ctx.dir, second.storage_key))
  end

  test "storage errors preserve a campaign and its records on deletion", ctx do
    {:ok, attachment} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "one.pdf")
    Application.put_env(:keila, Attachments, dir: nil)
    assert {:error, :storage_unavailable} = Mailings.delete_campaign(ctx.campaign.id)
    assert Mailings.get_campaign(ctx.campaign.id)
    assert Repo.get(CampaignAttachment, attachment.id)
    assert File.exists?(Path.join(ctx.dir, attachment.storage_key))
  end
end
