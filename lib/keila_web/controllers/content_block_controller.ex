defmodule KeilaWeb.ContentBlockController do
  use KeilaWeb, :controller
  alias Keila.Templates.{ContentBlock, ContentBlocks}
  import Phoenix.LiveView.Controller

  def index(conn, _params), do: render_index(conn, Ecto.Changeset.change(%ContentBlock{}))

  def create(conn, %{"block" => params}) do
    case ContentBlocks.create(conn.assigns.current_project.id, Map.take(params, ["name", "key"])) do
      {:ok, block} ->
        redirect(conn, to: Routes.content_block_path(conn, :edit, block.project_id, block.id))

      {:error, changeset} ->
        conn |> put_status(400) |> render_index(changeset)
    end
  end

  def edit(conn, %{"id" => id}) do
    project = conn.assigns.current_project
    block = ContentBlocks.get(project.id, id) || raise KeilaWeb.NotFoundError

    live_render(conn, KeilaWeb.ContentBlockEditLive,
      session: %{"current_project" => project, "block" => block, "locale" => Gettext.get_locale()}
    )
  end

  defp render_index(conn, changeset) do
    conn
    |> assign(:blocks, ContentBlocks.list(conn.assigns.current_project.id))
    |> assign(:changeset, changeset)
    |> put_meta(:title, "Inhaltsblöcke")
    |> render("index.html")
  end
end
