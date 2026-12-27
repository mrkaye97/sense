defmodule SenseWeb.ErrorHTML do
  use SenseWeb, :html

  def render(template, _assigns) do
    {title, explanation} = title_and_explanation(template)

    Layouts.root(%{
      page_title: title,
      inner_content: error_page(%{title: title, explanation: explanation})
    })
  end

  defp title_and_explanation("404.html"),
    do: {"Page not found", "The address may be wrong, or what was here may have been deleted."}

  # A form's CSRF token is the only thing that answers with a 403.
  defp title_and_explanation("403.html"),
    do: {"This page is out of date", "Go back, reload the page, and try again."}

  defp title_and_explanation("4" <> _),
    do: {"That didn't work", "Something about the request wasn't valid."}

  defp title_and_explanation(_template),
    do: {"Something went wrong", "This one isn't your fault. Try again in a moment."}

  defp error_page(assigns) do
    ~H"""
    <main class="mx-auto mt-32 w-72">
      <h1 class="mb-4 text-2xl font-medium">{@title}</h1>
      <p class="text-muted">{@explanation}</p>
      <p class="mt-4"><a href={~p"/"} class="accent-link">Go to the dashboard</a></p>
    </main>
    """
  end
end
