defmodule Keila.Contacts.LodgeProfile do
  @moduledoc "Project-scoped lodge fields, form validation and safe contact editing."
  import Ecto.Changeset
  import Ecto.Query
  alias Keila.Contacts.{Contact, CommunicationSuppression}
  alias Keila.Repo

  @keys ~w(anrede_normal anrede_orden logenstatus suchendenstatus grad loge arbeitskalender)
  @statuses [
    {"Suchender", "suchender"},
    {"Bruder Licht am Stein", "bruder_licht_am_stein"},
    {"Bruder extern", "bruder_extern"},
    {"Freund der Loge", "freund_der_loge"},
    {"Ausgetreten", "ausgetreten"},
    {"Blacklist", "blacklist"}
  ]
  @phases [
    "Unbeantwortet",
    "Erstkontakt E-Mail",
    "Ersttelefon",
    "Erstgespräch",
    "Ersteinladung zum Gästeabend",
    "Aktiver Gast",
    "Einladung On-Hold",
    "Aufnahme Antrag",
    "Aufgenommen",
    "Abgebrochen"
  ]

  def keys, do: @keys
  def statuses, do: @statuses
  def phases, do: @phases

  def project_ids,
    do: Application.get_env(:keila, __MODULE__, []) |> Keyword.get(:project_ids, [])

  def enabled?(project_id), do: project_id in project_ids()

  def blocked_status?(data) when is_map(data),
    do: data["logenstatus"] in ~w(ausgetreten blacklist Ausgetreten Blacklist)

  def blocked_status?(_), do: false

  def shipping_grade(value) when is_integer(value) and value in 1..11, do: min(value, 3)

  def shipping_grade(value) when is_binary(value) do
    case Integer.parse(value) do
      {grade, ""} -> shipping_grade(grade)
      _ -> nil
    end
  end

  def shipping_grade(_), do: nil

  def fingerprint(contact) do
    {contact.email, contact.first_name, contact.last_name, contact.external_id, contact.status,
     contact.data}
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end

  # Used by all standard contact changesets, including API and CSV imports.
  def prepare(changeset) do
    if enabled?(get_field(changeset, :project_id)) do
      changeset
      |> validate_profile()
      |> prepare_changes(&CommunicationSuppression.enforce/1)
    else
      changeset
    end
  end

  defp validate_profile(changeset) do
    case fetch_change(changeset, :data) do
      {:ok, data} when is_map(data) and not is_struct(data) ->
        Enum.reduce(@keys, changeset, fn key, acc ->
          case Map.fetch(data, key) do
            :error ->
              acc

            {:ok, value} ->
              case normalize(key, value) do
                {:ok, value} -> put_change(acc, :data, Map.put(get_field(acc, :data), key, value))
                :error -> add_error(acc, :data, error_message(key))
              end
          end
        end)

      _ ->
        changeset
    end
  end

  defp normalize("arbeitskalender", value) when value in [true, "true"], do: {:ok, true}

  defp normalize("arbeitskalender", value) when value in [false, "false", nil, ""],
    do: {:ok, false}

  defp normalize(_, value) when value in [nil, ""], do: {:ok, nil}
  defp normalize("grad", value) when is_integer(value) and value in 1..11, do: {:ok, value}

  defp normalize("grad", value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {grade, ""} when grade in 1..11 -> {:ok, grade}
      _ -> :error
    end
  end

  defp normalize("logenstatus", value) do
    case Enum.find(@statuses, fn {label, key} -> value in [label, key] end) do
      {_, key} -> {:ok, key}
      nil -> :error
    end
  end

  defp normalize("suchendenstatus", value) when value in @phases, do: {:ok, value}

  defp normalize(key, value)
       when key in ~w(anrede_normal anrede_orden loge) and is_binary(value) do
    if String.length(value) <= 500, do: {:ok, value}, else: :error
  end

  defp normalize(_, _), do: :error
  defp error_message("grad"), do: "Grad: bitte eine ganze Zahl von 1 bis 11 eingeben."

  defp error_message("logenstatus"),
    do: "Logenstatus: bitte einen Eintrag aus der Liste auswählen."

  defp error_message("suchendenstatus"),
    do: "Suchendenstatus: bitte einen Eintrag aus der Liste auswählen."

  defp error_message("arbeitskalender"),
    do: "Arbeitskalender zusenden: bitte Ja oder Nein wählen."

  defp error_message(key), do: "#{key}: maximal 500 Zeichen Text erlaubt."

  def form_params(contact, params) do
    with {:ok, extra} <- decode_extra(params["data"]),
         true <- is_map(params["lodge"] || %{}),
         true <- Enum.all?(@keys, &(not Map.has_key?(extra, &1))) do
      # The JSON editor contains only additional fields, never duplicate profile controls.
      data =
        (contact.data || %{})
        |> Map.merge(extra)
        |> Map.merge(Map.take(params["lodge"] || %{}, @keys))

      {:ok, Map.put(params, "data", data)}
    else
      _ ->
        {:error,
         contact
         |> change()
         |> add_error(
           :data,
           "Weitere Daten müssen ein JSON-Objekt ohne die separat angezeigten Logenfelder sein."
         )}
    end
  end

  defp decode_extra(value) when value in [nil, ""], do: {:ok, %{}}
  defp decode_extra(value) when is_map(value), do: {:ok, value}

  defp decode_extra(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, data} when is_map(data) -> {:ok, data}
      _ -> :error
    end
  end

  defp decode_extra(_), do: :error

  def create_contact(project_id, params) do
    with {:ok, params} <- form_params(%Contact{project_id: project_id}, params) do
      Keila.Contacts.create_contact(project_id, params)
    end
  end

  def update_contact(project_id, id, params) do
    Repo.transaction(fn ->
      contact =
        Repo.one!(
          from c in Contact,
            where: c.project_id == ^project_id and c.id == ^id,
            lock: "FOR UPDATE"
        )

      if params["profile_version"] != fingerprint(contact) do
        Repo.rollback(
          contact
          |> change()
          |> add_error(
            :data,
            "Der Kontakt wurde zwischenzeitlich geändert. Bitte neu laden und die Änderungen erneut prüfen."
          )
        )
      end

      with {:ok, prepared} <- form_params(contact, params),
           :ok <- maybe_release(contact, prepared),
           {:ok, updated} <- Keila.Contacts.update_contact(id, prepared, update_status: true) do
        updated
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp maybe_release(contact, %{"release_communication" => "true"} = params) do
    if blocked_status?(contact.data) or blocked_status?(params["data"]) or
         params["status"] != "active" or params["email"] != contact.email do
      {:error,
       contact
       |> change()
       |> add_error(
         :data,
         "Für die Freigabe zuerst den sperrenden Logenstatus speichern. Danach bei unveränderter E-Mail ausdrücklich freigeben und Versandstatus aktiv wählen."
       )}
    else
      CommunicationSuppression.release(contact.project_id, contact.email)

      {:ok, _} =
        Keila.Tracking.log_event("status_change", contact.id, %{
          "status" => "active",
          "reason" => "communication_released"
        })

      :ok
    end
  end

  defp maybe_release(_, _), do: :ok
end
