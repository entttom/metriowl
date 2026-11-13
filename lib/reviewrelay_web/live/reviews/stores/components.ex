defmodule ReviewRelayWeb.StoresLive.Components do
  @moduledoc """
  Building blocks of the store pages: the checklist of an account, the state mark of a check or matrix cell, and the
  credential forms of both stores. The forms are the same for “Connect account” (`/stores/new`) and the access tab of
  an account, so labels, hints and the step-up look identical everywhere.
  """
  use Phoenix.Component
  use Gettext, backend: ReviewRelayWeb.Gettext

  import ReviewRelayWeb.CoreComponents
  import ReviewRelayWeb.ReviewComponents, only: [tx: 2]

  alias ReviewRelayWeb.I18n

  attr :state, :atom, required: true
  attr :locale, :string, required: true

  @doc "Mark of a check state (symbol + screen-reader text)."
  def state_mark(assigns) do
    assigns = assign(assigns, symbol: symbol(assigns.state), label: state_label(assigns.state, assigns.locale))

    ~H"""
    <span class={"stMark stMark-#{@state}"} title={@label}>
      <span aria-hidden="true">{@symbol}</span><span class="srOnly">{@label}</span>
    </span>
    """
  end

  defp symbol(:ok), do: "✓"
  defp symbol(:pending), do: "…"
  defp symbol(:todo), do: "!"
  defp symbol(:error), do: "✕"
  defp symbol(:off), do: "–"
  defp symbol(_), do: "○"

  @doc "Spoken name of a state."
  def state_label(:ok, locale), do: I18n.tr(locale, "Funktioniert", "Works")
  def state_label(:pending, locale), do: I18n.tr(locale, "Wird eingerichtet", "Being set up")
  def state_label(:todo, locale), do: I18n.tr(locale, "Aktion nötig", "Action needed")
  def state_label(:error, locale), do: I18n.tr(locale, "Problem", "Problem")
  def state_label(:off, locale), do: I18n.tr(locale, "Ausgeschaltet", "Switched off")
  def state_label(_, locale), do: I18n.tr(locale, "Nicht eingerichtet", "Not set up")

  attr :checks, :list, required: true
  attr :locale, :string, required: true
  attr :id, :string, default: nil

  @doc "What works and what is missing, with the fix next to each entry."
  def checklist(assigns) do
    ~H"""
    <ul class="stChecklist" id={@id}>
      <li :for={check <- @checks} class={"stCheck stCheck-#{check.state}"} data-check={check.key} data-state={check.state}>
        <.state_mark state={check.state} locale={@locale} />
        <span class="stCheckText">
          <strong>{I18n.tr(@locale, elem(check.label, 0), elem(check.label, 1))}</strong>
          <span>{I18n.tr(@locale, elem(check.text, 0), elem(check.text, 1))}</span>
        </span>
        <.link :if={check.fix} class="button secondary sm stCheckFix" patch={check.fix.href}>
          {I18n.tr(@locale, elem(check.fix.label, 0), elem(check.fix.label, 1))}
        </.link>
      </li>
    </ul>
    """
  end

  attr :store, :atom, required: true

  @doc "Small store label (App Store / Google Play)."
  def store_tag(assigns) do
    ~H"""
    <span class={"stStoreTag stStoreTag-#{@store}"}>{ReviewRelayWeb.StoresLive.Data.store_name(@store)}</span>
    """
  end

  # ------------------------------------------------------------------------------------------------ forms

  attr :connection, :map, default: nil, doc: "nil = new account"
  attr :locale, :string, required: true

  @doc "Fields of an App Store Connect API key (Key ID, Issuer ID, key type, .p8)."
  def apple_fields(assigns) do
    ~H"""
    <div class="admGrid2">
      <.field
        label={tx("Name", "Name")}
        hint={
          tx(
            "Wie das Konto in ReviewRelay heißt, z. B. der Firmen- oder Kundenname.",
            "What the account is called in ReviewRelay, e.g. the company or client name."
          )
        }
        error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}
      >
        <input
          name="name"
          required
          maxlength="100"
          value={@connection && @connection.name}
          placeholder={tx("z. B. Meine Firma", "e.g. My company")}
          autocomplete="off"
        />
      </.field>
      <.field
        label={tx("Key-Typ", "Key type")}
        hint={
          tx("Steht in App Store Connect über der Schlüsselliste.", "Shown in App Store Connect above the list of keys.")
        }
      >
        <select name="keyType">
          <option value="team" selected={is_nil(@connection) or @connection.key_type == "team"}>Team API Key</option>
          <option value="individual" selected={@connection && @connection.key_type == "individual"}>
            Individual API Key
          </option>
        </select>
      </.field>
      <.field
        label="Key ID"
        hint={
          tx(
            "10 Zeichen – steht auch im Dateinamen AuthKey_<Key ID>.p8.",
            "10 characters – also part of the file name AuthKey_<Key ID>.p8."
          )
        }
        error={tx("Bitte die Key ID eingeben.", "Please enter the Key ID.")}
      >
        <input
          name="keyId"
          required
          value={@connection && @connection.key_id}
          placeholder="2X9R4HXF34"
          autocomplete="off"
          spellcheck="false"
          class="admMono"
        />
      </.field>
      <.field
        class="admIssuerField"
        label="Issuer ID"
        hint={tx("Nur für Team Keys erforderlich.", "Required for Team Keys only.")}
      >
        <input
          name="issuerId"
          value={@connection && @connection.issuer_id}
          placeholder="a1b2c3d4-…"
          autocomplete="off"
          spellcheck="false"
          class="admMono"
        />
      </.field>
    </div>
    <fieldset class="admFieldset">
      <legend>{tx("Privater Schlüssel (.p8)", "Private key (.p8)")}</legend>
      <p :if={@connection} class="fieldHint">
        {tx(
          "Ein Schlüssel ist gespeichert. Nur zum Ersetzen eine neue Datei wählen oder den Inhalt einfügen.",
          "A key is stored. Only choose a new file or paste the contents to replace it."
        )}
      </p>
      <.field label={
        if @connection,
          do: tx("Neue .p8-Datei hochladen", "Upload new .p8 file"),
          else: tx(".p8-Datei hochladen", "Upload .p8 file")
      }>
        <input
          type="file"
          accept=".p8,application/pkcs8,text/plain"
          id={"p8-#{(@connection && @connection.id) || "new"}"}
          phx-hook="P8File"
          data-locale={@locale}
        />
      </.field>
      <.field label={tx("… oder Inhalt einfügen", "… or paste the contents")} optional={tx("alternativ", "alternative")}>
        <textarea
          name="privateKey"
          placeholder="-----BEGIN PRIVATE KEY-----"
          autocomplete="off"
          spellcheck="false"
          class="admMono"
        ></textarea>
      </.field>
    </fieldset>
    """
  end

  attr :connection, :map, default: nil, doc: "nil = new account"

  @doc "Fields of a Google Play service account."
  def google_fields(assigns) do
    ~H"""
    <.field
      label={tx("Name", "Name")}
      hint={
        tx(
          "Wie das Konto in ReviewRelay heißt, z. B. der Firmen- oder Kundenname.",
          "What the account is called in ReviewRelay, e.g. the company or client name."
        )
      }
      error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}
    >
      <input
        name="name"
        required
        maxlength="100"
        value={@connection && @connection.name}
        placeholder={tx("z. B. Meine Firma", "e.g. My company")}
        autocomplete="off"
      />
    </.field>
    <.field
      label={tx("Service-Account-JSON", "Service account JSON")}
      hint={
        if @connection,
          do:
            tx(
              "Ein Schlüssel ist gespeichert. Nur zum Ersetzen den neuen JSON-Inhalt einfügen.",
              "A key is stored. Only paste new JSON contents to replace it."
            ),
          else:
            tx(
              "Der Inhalt der JSON-Schlüsseldatei aus der Google Cloud Console (enthält client_email und private_key).",
              "The contents of the JSON key file from the Google Cloud Console (contains client_email and private_key)."
            )
      }
      error={tx("Bitte den JSON-Inhalt einfügen.", "Please paste the JSON contents.")}
    >
      <textarea
        name="serviceAccountJson"
        required={is_nil(@connection)}
        placeholder={~s({"client_email":"…","private_key":"…"})}
        autocomplete="off"
        spellcheck="false"
        class="admMono"
      ></textarea>
    </.field>
    """
  end
end
