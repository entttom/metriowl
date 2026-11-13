defmodule ReviewRelay.Notifications.Bundle do
  @moduledoc """
  One notification per user for many app-related items of one run (owner: Notifications). Used for scheduled
  reports, so 33 apps produce one "Weekly report · 4 apps with activity" instead of 33 notifications.

  Per recipient: only items of apps the user may access (`:recipients`), minus muted apps
  (`Preferences.app_muted?/3`); nothing at all when no item is left. With `due?: true` a user is only notified from
  the digest hour on (`Preferences.report_due?/2`); later runs pick the user up, and `:group_key` makes sure every
  user gets the bundle once (`Core.create/4`).
  """

  alias ReviewRelay.Notifications.{Core, Preferences, SalesLink, UserLocale}

  @default_limit 8

  @doc """
  Creates the bundles. `items` are maps with `:app_id` (nil = workspace-wide). Options:

  * `:type` (required), `:group_key` (required), `:report_kind`
  * `:recipients` – `fn app_id -> [user] end`, enabled users who may see the item (required)
  * `:title` – `fn items, locale -> String.t()` (required)
  * `:line` – `fn item, locale -> String.t()` (required)
  * `:link` – in-app path appended as last body line (`SalesLink`)
  * `:limit` – lines shown before "… and N more" (default #{@default_limit})
  * `:due?` (default false), `:now` (default now), `:locale` (fixed locale, tests)

  Returns the number of notifications created.
  """
  def notify(tenant_id, items, opts) do
    type = Keyword.fetch!(opts, :type)
    recipients = Keyword.fetch!(opts, :recipients)
    english = UserLocale.english_users(tenant_id)

    items
    |> Enum.flat_map(fn item -> Enum.map(recipients.(item[:app_id]), &{&1.id, item}) end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.count(fn {user_id, user_items} ->
      prefs = Preferences.for_user(tenant_id, user_id)
      user_items = user_items |> Enum.uniq() |> Enum.reject(&Preferences.app_muted?(prefs, type, &1[:app_id]))
      locale = opts[:locale] || UserLocale.for_user(english, user_id)

      user_items != [] and due?(prefs, opts) and
        match?({:ok, _}, create(tenant_id, user_id, type, user_items, locale, opts))
    end)
  end

  defp due?(prefs, opts) do
    not Keyword.get(opts, :due?, false) or Preferences.report_due?(prefs, Keyword.get(opts, :now, DateTime.utc_now()))
  end

  defp create(tenant_id, user_id, type, items, locale, opts) do
    Core.create(tenant_id, user_id, type,
      title: opts[:title].(items, locale),
      body: body(items, locale, opts),
      app_id: single_app_id(items),
      group_key: Keyword.fetch!(opts, :group_key),
      report_kind: opts[:report_kind]
    )
  end

  defp body(items, locale, opts) do
    {shown, rest} = Enum.split(items, Keyword.get(opts, :limit, @default_limit))

    shown
    |> Enum.map(&opts[:line].(&1, locale))
    |> Kernel.++(more(length(rest), locale))
    |> Enum.join("\n")
    |> SalesLink.append(opts[:link])
  end

  defp more(0, _locale), do: []
  defp more(1, "en"), do: ["… and 1 more app"]
  defp more(1, _locale), do: ["… und 1 weitere App"]
  defp more(n, "en"), do: ["… and #{n} more apps"]
  defp more(n, _locale), do: ["… und #{n} weitere Apps"]

  defp single_app_id([%{app_id: app_id}]), do: app_id
  defp single_app_id(_items), do: nil
end
