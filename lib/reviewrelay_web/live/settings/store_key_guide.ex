defmodule ReviewRelayWeb.StoreKeyGuide do
  @moduledoc """
  Step-by-step guides for the onboarding store step: where to get the App Store Connect API key (Key ID, Issuer ID,
  .p8 file) and the Google Play service account JSON. Each step has a schematic illustration of the vendor page
  (HTML/CSS mock-ups, theme-aware, no external images); the labels inside the mock-ups follow the English vendor UI.
  """
  use Phoenix.Component
  use Gettext, backend: ReviewRelayWeb.Gettext

  alias Phoenix.LiveView.JS

  # Vendor pages (sign-in required) and the vendors' own help pages.
  @links %{
    asc: "https://appstoreconnect.apple.com/access/integrations/api",
    asc_help: "https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api",
    asc_doc: "https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api",
    asc_reviews_help:
      "https://developer.apple.com/help/app-store-connect/monitor-ratings-and-reviews/respond-to-reviews",
    gcp_project: "https://console.cloud.google.com/projectcreate",
    gcp_api: "https://console.cloud.google.com/apis/library/androidpublisher.googleapis.com",
    gcp_accounts: "https://console.cloud.google.com/iam-admin/serviceaccounts",
    gcp_keys_help: "https://docs.cloud.google.com/iam/docs/keys-create-delete",
    gcp_policy_help:
      "https://docs.cloud.google.com/resource-manager/docs/organization-policy/restricting-service-accounts",
    play: "https://play.google.com/console",
    play_users_help: "https://support.google.com/googleplay/android-developer/answer/9844686",
    play_api_doc: "https://developers.google.com/android-publisher/getting_started"
  }
  @sample_json """
  {
    "type": "service_account",
    "project_id": "your-project",
    "private_key_id": "1a2b3c4d…",
    "private_key": "-----BEGIN PRIVATE KEY-----\\n…",
    "client_email": "reviewrelay@your-project.iam.gserviceaccount.com",
    …
  }\
  """

  attr :id, :string, required: true

  def app_store(assigns) do
    assigns = assign(assigns, links: @links)

    ~H"""
    <details class="helpDisclosure kgGuide" id={@id} phx-mounted={JS.ignore_attributes("open")}>
      <summary>{dgettext("settings", "Step-by-step guide: how to get the Key ID, Issuer ID and .p8 file")}</summary>
      <div class="kgBody">
        <p class="kgIntro">
          {dgettext(
            "settings",
            "Takes about 3 minutes. You need the Account Holder or Admin role in App Store Connect. The illustrations are schematic and show the English interface."
          )}
        </p>
        <.links>
          <.vendor_link href={@links.asc_doc} docs>{dgettext("settings", "Apple’s official guide")}</.vendor_link>
        </.links>
        <ol class="kgSteps">
          <.step n={1} title={dgettext("settings", "Open the API keys in App Store Connect")}>
            <p>
              {dgettext(
                "settings",
                "Sign in to App Store Connect and open “Users and Access” → “Integrations” → “App Store Connect API”."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Using the API for the first time? The Account Holder has to click “Request Access” once and accept the terms."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.asc}>{dgettext("settings", "Open App Store Connect")}</.vendor_link>
              <.vendor_link href={@links.asc_help} docs>{dgettext("settings", "Apple Help: App Store Connect API")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "App Store Connect: “Users and Access”, tab “Integrations”, section “App Store Connect API” highlighted."
              )
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgNav">
                  <span>Apps</span><span>Analytics</span><span>Trends</span><span class="kgHi">Users and Access</span>
                </div>
                <div class="kgTabs"><span>People</span><span>Sandbox</span><span class="kgHi">Integrations</span></div>
                <div class="kgSplit">
                  <div class="kgSide">
                    <span class="kgHi">App Store Connect API</span><span>In-App Purchase</span><span>Shared Secret</span>
                  </div>
                  <div class="kgMain"><span class="kgSkel"></span><span class="kgSkel short"></span></div>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={2} title={dgettext("settings", "Generate a Team Key")}>
            <p>
              {dgettext(
                "settings",
                "On the “Team Keys” tab click “+” (or “Generate API Key”). Enter a name such as ReviewRelay, choose the access “Customer Support” and click “Generate”."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "“Customer Support” is enough: with it ReviewRelay can read reviews and publish responses – the key needs no further rights. Creating the key itself still requires the Account Holder or Admin role."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.asc}>{dgettext("settings", "Open Team Keys")}</.vendor_link>
              <.vendor_link href={@links.asc_reviews_help} docs>{dgettext("settings", "Apple Help: respond to reviews")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Dialog “Generate API Key” with the name ReviewRelay and the access “Customer Support” highlighted."
              )
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgDialog">
                  <strong>Generate API Key</strong>
                  <span class="kgLabel">Name</span>
                  <span class="kgInput">ReviewRelay</span>
                  <span class="kgLabel">Access</span>
                  <span class="kgInput kgHi">Customer Support <span class="kgCaret"></span></span>
                  <span class="kgActions"><span class="kgBtn">Cancel</span><span class="kgBtn primary">Generate</span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={3} title={dgettext("settings", "Copy the Issuer ID")}>
            <p>
              {dgettext(
                "settings",
                "Above the key list you see the Issuer ID – a long ID with dashes that is the same for every key of your team. Copy it into the “Issuer ID” field below."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.asc}>{dgettext("settings", "Open Team Keys")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext("settings", "Tab “Team Keys”: the Issuer ID above the key list is highlighted, with a Copy button.")
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgTabs"><span class="kgOn">Team Keys</span><span>Individual Keys</span></div>
                <div class="kgKv kgHi">
                  <span class="kgLabel">Issuer ID</span>
                  <span class="kgMono">a1b2c3d4-5e6f-47a8-9b0c-1d2e3f4a5b6c</span>
                  <span class="kgBtn sm">Copy</span>
                  <span class="kgTag">→ Issuer ID</span>
                </div>
                <div class="kgTable kgDim">
                  <span>Name</span><span>Key ID</span><span>Access</span><span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={4} title={dgettext("settings", "Copy the Key ID and download the .p8 file")}>
            <p>
              {dgettext(
                "settings",
                "The new key appears in the list. Copy its Key ID (10 characters) into the “Key ID” field and click “Download API Key”."
              )}
            </p>
            <p class="kgNote warn">
              {dgettext(
                "settings",
                "Apple offers the download only once. Keep the file somewhere safe – if it is lost, revoke the key and generate a new one."
              )}
            </p>
            <p class="kgNote">
              {dgettext("settings", "Tip: the file name AuthKey_<Key ID>.p8 contains the Key ID as well.")}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "Key list with the row ReviewRelay: Key ID 2X9R4HXF34 and the link “Download API Key” are highlighted; the download is called AuthKey_2X9R4HXF34.p8."
              )
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgTabs"><span class="kgOn">Team Keys</span><span>Individual Keys</span></div>
                <div class="kgTable">
                  <span class="kgTh">Name</span><span class="kgTh">Key ID</span><span class="kgTh kgOpt">Access</span><span class="kgTh"></span>
                  <span>ReviewRelay</span>
                  <span class="kgCell"><span class="kgMono kgHi">2X9R4HXF34</span><span class="kgTag">→ Key ID</span></span>
                  <span class="kgOpt">Customer Support</span>
                  <span class="kgCell"><span class="kgLinkMock kgHi">Download API Key</span><span class="kgTag">→ .p8</span></span>
                </div>
                <div class="kgFile"><span class="kgFileIcon" aria-hidden="true"></span>AuthKey_2X9R4HXF34.p8</div>
              </.window>
            </:shot>
          </.step>

          <.step n={5} title={dgettext("settings", "Enter everything here")}>
            <p>
              {dgettext(
                "settings",
                "Key type “Team API Key”, the Key ID, the Issuer ID and the .p8 file (or its pasted contents) – then “Connect and test”. ReviewRelay checks the key with Apple right away."
              )}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "Mapping: Issuer ID to the Issuer ID field, Key ID to the Key ID field, AuthKey file to the private key field."
              )
            }>
              <div class="kgMap">
                <span class="kgMapHead">App Store Connect</span><span></span><span class="kgMapHead">ReviewRelay</span>
                <span class="kgMono">a1b2c3d4-…</span><span class="kgArrow" aria-hidden="true"></span><span>Issuer ID</span>
                <span class="kgMono">2X9R4HXF34</span><span class="kgArrow" aria-hidden="true"></span><span>Key ID</span>
                <span class="kgMono">AuthKey_….p8</span><span class="kgArrow" aria-hidden="true"></span><span>{dgettext(
                  "settings",
                  "Private key (.p8 file)"
                )}</span>
              </div>
            </:shot>
          </.step>
        </ol>
        <div class="kgAside">
          <strong>{dgettext("settings", "Individual API Key instead?")}</strong>
          <p>
            {dgettext(
              "settings",
              "Click your name at the top right in App Store Connect → “Edit Profile” → “Individual API Key” → “Generate API Key”. Choose the key type “Individual API Key” here and leave the Issuer ID empty. The key acts with your own user’s permissions."
            )}
          </p>
          <.links>
            <.vendor_link href={@links.asc_doc} docs>{dgettext("settings", "Apple’s guide to individual keys")}</.vendor_link>
          </.links>
        </div>
      </div>
    </details>
    """
  end

  attr :id, :string, required: true

  def google_play(assigns) do
    assigns =
      assign(assigns,
        links: @links,
        sample_json: @sample_json
      )

    ~H"""
    <details class="helpDisclosure kgGuide" id={@id} phx-mounted={JS.ignore_attributes("open")}>
      <summary>{dgettext("settings", "Step-by-step guide: how to get the service account JSON")}</summary>
      <div class="kgBody">
        <p class="kgIntro">
          {dgettext(
            "settings",
            "Takes about 5 minutes. You need a Google Cloud project (free) and the Admin role in the Play Console. The illustrations are schematic and show the English interface."
          )}
        </p>
        <.links>
          <.vendor_link href={@links.play_api_doc} docs>{dgettext("settings", "Google’s official guide")}</.vendor_link>
        </.links>
        <ol class="kgSteps">
          <.step n={1} title={dgettext("settings", "Enable the Google Play API")}>
            <p>
              {dgettext(
                "settings",
                "Open the Google Cloud Console, select a project at the top (or create one, e.g. “reviewrelay”) and enable the “Google Play Android Developer API”."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gcp_api}>{dgettext("settings", "Open the API in Google Cloud")}</.vendor_link>
              <.vendor_link href={@links.gcp_project}>{dgettext("settings", "Create a project")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Google Cloud API library: “Google Play Android Developer API” with the Enable button highlighted."
              )
            }>
              <.window url="console.cloud.google.com/apis/library/androidpublisher…">
                <div class="kgNav"><span class="kgPill">reviewrelay <span class="kgCaret"></span></span></div>
                <div class="kgApi">
                  <span class="kgApiIcon" aria-hidden="true"></span>
                  <span class="kgApiText"><strong>Google Play Android Developer API</strong><small>Google Enterprise API</small></span>
                </div>
                <span class="kgBtn primary kgHi">Enable</span>
              </.window>
            </:shot>
          </.step>

          <.step n={2} title={dgettext("settings", "Create a service account")}>
            <p>
              {dgettext(
                "settings",
                "Under “IAM & Admin” → “Service Accounts” click “+ Create service account”. Enter a name such as reviewrelay and click “Create and continue”. Skip the optional roles and finish with “Done” – the permissions are granted in the Play Console."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gcp_accounts}>{dgettext("settings", "Open service accounts")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Form “Create service account” with the name reviewrelay; the email address ending in iam.gserviceaccount.com is highlighted."
              )
            }>
              <.window url="console.cloud.google.com/iam-admin/serviceaccounts/create">
                <div class="kgDialog flat">
                  <strong>Create service account</strong>
                  <span class="kgLabel">Service account name</span>
                  <span class="kgInput">reviewrelay</span>
                  <span class="kgLabel">Email address</span>
                  <span class="kgInput kgMono kgHi">reviewrelay@your-project.iam.gserviceaccount.com</span>
                  <span class="kgActions start"><span class="kgBtn primary">Create and continue</span><span class="kgBtn">Done</span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={3} title={dgettext("settings", "Create a JSON key")}>
            <p>
              {dgettext(
                "settings",
                "Open the new service account, switch to the “Keys” tab and choose “Add key” → “Create new key” → “JSON” → “Create”. Your browser downloads a .json file – that is the file ReviewRelay needs."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Google says key creation is disabled? Then an organization policy blocks it (iam.disableServiceAccountKeyCreation) – an organization admin has to allow it for this project."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gcp_accounts}>{dgettext("settings", "Open service accounts")}</.vendor_link>
              <.vendor_link href={@links.gcp_keys_help} docs>{dgettext("settings", "Google Help: create keys")}</.vendor_link>
              <.vendor_link href={@links.gcp_policy_help} docs>{dgettext("settings", "Google Help: organization policy")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Tab “Keys” of the service account: menu “Add key” → “Create new key”, key type JSON selected; the download is a .json file."
              )
            }>
              <.window url="console.cloud.google.com/iam-admin/serviceaccounts/…/keys">
                <div class="kgTabs">
                  <span>Details</span><span>Permissions</span><span class="kgOn kgHi">Keys</span><span>Metrics</span>
                </div>
                <div class="kgMenuWrap">
                  <span class="kgBtn">Add key <span class="kgCaret"></span></span>
                  <span class="kgMenu"><span class="kgHi">Create new key</span><span>Upload existing key</span></span>
                </div>
                <div class="kgRadios">
                  <span class="kgRadio on kgHi">JSON</span><span class="kgRadio">P12</span>
                </div>
                <div class="kgFile"><span class="kgFileIcon" aria-hidden="true"></span>your-project-1a2b3c4d5e6f.json</div>
              </.window>
            </:shot>
          </.step>

          <.step n={4} title={dgettext("settings", "Grant access in the Play Console")}>
            <p>
              {dgettext(
                "settings",
                "In the Play Console open “Users and permissions” → “Invite new users”. Email address: the service account’s address (client_email in the JSON file). Under “App permissions” add your apps and allow “View app information and download bulk reports (read-only)” and “Reply to reviews”. Then click “Invite user” – a service account doesn’t have to accept."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Google can take a while – sometimes up to 24 hours – until new permissions take effect. If the test fails right away, try again later."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.play}>{dgettext("settings", "Open the Play Console")}</.vendor_link>
              <.vendor_link href={@links.play_users_help} docs>{dgettext(
                "settings",
                "Play Console Help: users and permissions"
              )}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Play Console “Invite new users”: service account email entered, app permissions “View app information” and “Reply to reviews” checked."
              )
            }>
              <.window url="play.google.com/console/…/users-and-permissions/invite">
                <div class="kgDialog flat">
                  <strong>Invite new users</strong>
                  <span class="kgLabel">Email addresses</span>
                  <span class="kgInput kgMono">reviewrelay@your-project.iam.gserviceaccount.com</span>
                  <span class="kgLabel">App permissions · My App</span>
                  <span class="kgChecks kgHi">
                    <span class="kgCheck on">View app information and download bulk reports (read-only)</span>
                    <span class="kgCheck on">Reply to reviews</span>
                    <span class="kgCheck">Release to production …</span>
                  </span>
                  <span class="kgActions"><span class="kgBtn primary">Invite user</span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={5} title={dgettext("settings", "Paste the JSON here")}>
            <p>
              {dgettext(
                "settings",
                "Open the downloaded .json file in a text editor, copy the entire contents and paste them into the “Service account JSON” field below. In the next step you add your Android app by its package name."
              )}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "Contents of the JSON file with type, client_email and private_key – the whole file is copied."
              )
            }>
              <pre class="kgCode kgHi"><span class="kgTag">→ {dgettext("settings", "copy everything")}</span>{@sample_json}</pre>
            </:shot>
          </.step>
        </ol>
      </div>
    </details>
    """
  end

  attr :n, :integer, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  slot :shot, required: true do
    attr :label, :string, required: true
  end

  defp step(assigns) do
    ~H"""
    <li class="kgStep">
      <div class="kgText">
        <h4><span class="kgNum" aria-hidden="true">{@n}</span>{@title}</h4>
        {render_slot(@inner_block)}
      </div>
      <figure :for={shot <- @shot} class="kgShot" role="img" aria-label={shot.label}>
        {render_slot(shot)}
      </figure>
    </li>
    """
  end

  attr :url, :string, required: true
  slot :inner_block, required: true

  defp window(assigns) do
    ~H"""
    <div class="kgWin">
      <div class="kgBar"><span class="kgDots"></span><span class="kgUrl">{@url}</span></div>
      <div class="kgPage">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  slot :inner_block, required: true

  defp links(assigns) do
    ~H"""
    <p class="kgLinks">{render_slot(@inner_block)}</p>
    """
  end

  attr :href, :string, required: true
  attr :docs, :boolean, default: false, doc: "a help page of the vendor instead of the vendor console"
  slot :inner_block, required: true

  defp vendor_link(assigns) do
    ~H"""
    <a class={["kgLink", @docs && "docs"]} href={@href} target="_blank" rel="noopener noreferrer">
      {render_slot(@inner_block)}<span aria-hidden="true"> ↗</span><span class="srOnly">{dgettext(
        "settings",
        "(opens in a new tab)"
      )}</span>
    </a>
    """
  end
end
