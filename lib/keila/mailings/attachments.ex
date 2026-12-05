defmodule Keila.Mailings.Attachments do
  @moduledoc """
  Private PDF attachments for campaigns. Files are never exposed by the web router.

  Mutations lock the campaign row, serializing uploads, scheduling and delivery.
  Files created or removed during a database transaction are compensated on rollback.
  """
  import Ecto.Query
  alias Keila.Repo
  alias Keila.Mailings.{Campaign, CampaignAttachment}
  require Logger

  @journal_key {__MODULE__, :file_operations}
  @defaults [
    allowed_types: ["application/pdf"],
    max_file_size: 5_000_000,
    max_total_size: 10_000_000,
    max_count: 5
  ]

  def limits do
    Keyword.merge(@defaults, Application.get_env(:keila, __MODULE__, []))
  end

  def editable?(%Campaign{sent_at: nil, scheduled_for: nil}), do: true
  def editable?(_), do: false

  def list_attachments(campaign_id) do
    from(a in CampaignAttachment,
      where: a.campaign_id == ^campaign_id,
      order_by: [asc: a.position, asc: a.id]
    )
    |> Repo.all()
  end

  def add_attachment(campaign_id, source_path, original_filename) do
    with {:ok, filename} <- sanitize_filename(original_filename),
         :ok <- validate_type(filename),
         {:ok, data} <- read_bytes(source_path, limits()[:max_file_size]),
         :ok <- validate_magic(data) do
      transaction(fn ->
        campaign_id |> lock_campaign!() |> ensure_editable!()
        existing = list_attachments(campaign_id)
        ensure_capacity!(existing, [byte_size(data)])
        insert_file!(campaign_id, filename, data, next_position(existing))
      end)
    end
  end

  def remove_attachment(campaign_id, attachment_id) do
    transaction(fn ->
      campaign_id |> lock_campaign!() |> ensure_editable!()

      attachment =
        Repo.one(
          from(a in CampaignAttachment,
            where: a.id == ^attachment_id and a.campaign_id == ^campaign_id
          )
        ) ||
          Repo.rollback(:not_found)

      stage_removal!(attachment)
      Repo.delete!(attachment)
      :ok
    end)
    |> normalize_ok()
  end

  @doc "Loads all bytes before delivery, failing closed if any file is missing or changed."
  def put_attachments(email, nil), do: {:ok, email}

  def put_attachments(email, campaign_id) do
    # Swoosh prepends attachments, so traverse the stored positions in reverse.
    campaign_id
    |> list_attachments()
    |> Enum.reverse()
    |> Enum.reduce_while({:ok, email}, fn attachment, {:ok, email} ->
      case read_attachment(attachment) do
        {:ok, data} ->
          mime_attachment =
            Swoosh.Attachment.new({:data, data},
              filename: attachment.filename,
              content_type: attachment.content_type
            )

          {:cont, {:ok, Swoosh.Email.attachment(email, mime_attachment)}}

        {:error, reason} ->
          {:halt, {:error, {:attachment_unavailable, attachment.id, reason}}}
      end
    end)
  end

  def copy_attachments(from_campaign_id, to_campaign_id) do
    transaction(fn ->
      campaigns =
        from(c in Campaign,
          where: c.id in ^[from_campaign_id, to_campaign_id],
          order_by: c.id,
          lock: "FOR UPDATE"
        )
        |> Repo.all()
        |> Map.new(&{&1.id, &1})

      unless Map.has_key?(campaigns, from_campaign_id) and Map.has_key?(campaigns, to_campaign_id),
        do: Repo.rollback(:not_found)

      destination = Map.fetch!(campaigns, to_campaign_id)
      ensure_editable!(destination)

      if Map.fetch!(campaigns, from_campaign_id).project_id != destination.project_id,
        do: Repo.rollback(:different_project)

      source = list_attachments(from_campaign_id)
      existing = list_attachments(to_campaign_id)
      ensure_capacity!(existing, Enum.map(source, & &1.size))
      position = next_position(existing)

      source
      |> Enum.with_index(position)
      |> Enum.map(fn {attachment, position} ->
        data = unwrap!(read_attachment(attachment))
        insert_file!(to_campaign_id, attachment.filename, data, position)
      end)
    end)
  end

  @doc "Removes attachment records and their private files, including for sent campaigns."
  def delete_all_for_campaign(campaign_id) do
    transaction(fn ->
      # A missing campaign has no attachments because of the foreign key.
      Repo.one(from(c in Campaign, where: c.id == ^campaign_id, lock: "FOR UPDATE"))
      Enum.each(list_attachments(campaign_id), &stage_removal!/1)
      Repo.delete_all(from(a in CampaignAttachment, where: a.campaign_id == ^campaign_id))
      :ok
    end)
    |> normalize_ok()
  end

  @doc false
  def transaction(fun) do
    if Process.get(@journal_key) do
      Repo.transaction(fun)
    else
      Process.put(@journal_key, [])

      try do
        result = Repo.transaction(fun)
        finish_files(Process.get(@journal_key), match?({:ok, _}, result))
        result
      catch
        kind, reason ->
          finish_files(Process.get(@journal_key), false)
          :erlang.raise(kind, reason, __STACKTRACE__)
      after
        Process.delete(@journal_key)
      end
    end
  end

  defp lock_campaign!(id) do
    Repo.one(from(c in Campaign, where: c.id == ^id, lock: "FOR UPDATE")) ||
      Repo.rollback(:not_found)
  end

  defp ensure_editable!(campaign) do
    unless editable?(campaign), do: Repo.rollback(:campaign_locked)
  end

  defp ensure_capacity!(existing, sizes) do
    config = limits()
    if Enum.any?(sizes, &(&1 > config[:max_file_size])), do: Repo.rollback(:file_too_large)
    if length(existing) + length(sizes) > config[:max_count], do: Repo.rollback(:too_many_files)

    if Enum.sum(Enum.map(existing, & &1.size)) + Enum.sum(sizes) > config[:max_total_size],
      do: Repo.rollback(:total_too_large)
  end

  defp next_position([]), do: 0
  defp next_position(attachments), do: Enum.max(Enum.map(attachments, & &1.position)) + 1

  defp sanitize_filename(filename) when is_binary(filename) do
    if String.valid?(filename) do
      filename = filename |> String.replace("\\", "/") |> Path.basename()
      filename = Regex.replace(~r/\p{C}/u, filename, "") |> String.trim()

      if String.length(filename) in 1..255, do: {:ok, filename}, else: {:error, :invalid_filename}
    else
      {:error, :invalid_filename}
    end
  end

  defp sanitize_filename(_), do: {:error, :invalid_filename}

  defp validate_type(filename) do
    if String.downcase(Path.extname(filename)) == ".pdf" and
         "application/pdf" in limits()[:allowed_types], do: :ok, else: {:error, :invalid_type}
  end

  defp validate_magic("%PDF-" <> _), do: :ok
  defp validate_magic(_), do: {:error, :invalid_type}

  defp read_bytes(path, maximum) do
    case File.open(path, [:read, :binary], fn device -> IO.binread(device, maximum + 1) end) do
      {:ok, data} when is_binary(data) and byte_size(data) <= maximum -> {:ok, data}
      {:ok, data} when is_binary(data) -> {:error, :file_too_large}
      {:ok, :eof} -> {:ok, ""}
      {:ok, {:error, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp directory do
    case limits()[:dir] do
      dir when is_binary(dir) and dir != "" -> {:ok, Path.expand(dir)}
      _ -> {:error, :storage_unavailable}
    end
  end

  defp storage_path(key) do
    with true <- is_binary(key) and Regex.match?(~r/\A[0-9a-f-]{36}\.pdf\z/, key),
         {:ok, _} <- Ecto.UUID.cast(String.trim_trailing(key, ".pdf")),
         {:ok, dir} <- directory() do
      {:ok, Path.join(dir, key)}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_storage_key}
    end
  end

  defp insert_file!(campaign_id, filename, data, position) do
    key = Ecto.UUID.generate() <> ".pdf"
    path = unwrap!(storage_path(key))
    dir = Path.dirname(path)
    check!(File.mkdir_p(dir))
    check!(File.chmod(dir, 0o700))
    device = unwrap!(File.open(path, [:write, :binary, :exclusive]))
    journal({:created, path})

    try do
      check!(File.chmod(path, 0o600))
      check!(IO.binwrite(device, data))
    after
      File.close(device)
    end

    CampaignAttachment.creation_changeset(%{
      campaign_id: campaign_id,
      filename: filename,
      content_type: "application/pdf",
      size: byte_size(data),
      sha256: digest(data),
      storage_key: key,
      position: position
    })
    |> Repo.insert()
    |> unwrap!()
  end

  defp read_attachment(attachment) do
    with {:ok, path} <- storage_path(attachment.storage_key),
         {:ok, %{type: :regular}} <- File.lstat(path),
         {:ok, data} <- read_bytes(path, attachment.size),
         true <- byte_size(data) == attachment.size and digest(data) == attachment.sha256 do
      {:ok, data}
    else
      {:error, _} = error -> error
      _ -> {:error, :integrity_check_failed}
    end
  end

  defp stage_removal!(attachment) do
    path = unwrap!(storage_path(attachment.storage_key))
    staged = Path.join(Path.dirname(path), ".deleted-" <> Ecto.UUID.generate())

    case File.rename(path, staged) do
      :ok -> journal({:removed, path, staged})
      {:error, :enoent} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp journal(operation), do: Process.put(@journal_key, [operation | Process.get(@journal_key)])

  defp finish_files(operations, committed?) do
    Enum.each(operations, fn operation ->
      result =
        case {operation, committed?} do
          {{:created, _path}, true} -> :ok
          {{:created, path}, false} -> File.rm(path)
          {{:removed, _path, staged}, true} -> File.rm(staged)
          {{:removed, path, staged}, false} -> File.rename(staged, path)
        end

      case result do
        :ok ->
          :ok

        {:error, :enoent} ->
          :ok

        {:error, reason} ->
          Logger.error("Campaign attachment file cleanup failed: #{inspect(reason)}")
      end
    end)
  end

  defp digest(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  defp unwrap!({:ok, value}), do: value
  defp unwrap!({:error, reason}), do: Repo.rollback(reason)
  defp check!(:ok), do: :ok
  defp check!({:error, reason}), do: Repo.rollback(reason)
  defp normalize_ok({:ok, :ok}), do: :ok
  defp normalize_ok(error), do: error
end
