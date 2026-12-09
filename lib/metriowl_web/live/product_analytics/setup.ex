defmodule MetriOwlWeb.ProductAnalyticsLive.Setup do
  @moduledoc """
  `/usage/setup`: step-by-step guide for adding the MetriOwl SDK (recommended; the official Aptabase SDK as an
  alternative) to an app and sending events to this MetriOwl. Tabs (`?platform=`) iOS/iPadOS, macOS, Android; every snippet carries this server's host and – for
  admins – a real key of the chosen app (`?key=`). Other users see a placeholder and are told to ask an admin for the
  key (keys are managed by admins only). The same content as `docs/PRODUCT_ANALYTICS_SDK.md`, but reachable inside
  every installation.
  """
  use MetriOwlWeb, :live_view

  alias MetriOwl.Actor
  alias MetriOwl.ProductAnalytics.Keys
  alias MetriOwlWeb.SettingsComponents

  @platforms ~w(ios macos android web other)
  @web_repo "https://github.com/aptabase/aptabase-js"
  # Other official Aptabase SDKs (not verified against MetriOwl): name, repository, key platform.
  @other_sdks [
    {"Electron", "https://github.com/aptabase/aptabase-electron"},
    {"Tauri", "https://github.com/aptabase/tauri-plugin-aptabase"},
    {"React Native", "https://github.com/aptabase/aptabase-react-native"},
    {"Flutter", "https://github.com/aptabase/aptabase_flutter"},
    {".NET MAUI", "https://github.com/aptabase/aptabase-maui"},
    {"Unity", "https://github.com/aptabase/aptabase-unity"},
    {"Unreal Engine", "https://github.com/aptabase/aptabase-unreal"},
    {"NativeScript", "https://github.com/nstudio/nativescript-plugins/tree/main/packages/nativescript-aptabase"}
  ]
  @swift_repo "https://github.com/aptabase/aptabase-swift"
  @metriowl_swift_repo "https://github.com/entttom/metriowl-swift"
  @metriowl_kotlin_repo "https://github.com/entttom/metriowl-kotlin"
  @kotlin_repo "https://github.com/aptabase/aptabase-kotlin"

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor
    admin? = Actor.admin?(actor)

    {:ok,
     assign(socket,
       page_title: dgettext("product_analytics", "Add the SDK"),
       is_admin: admin?,
       keys: if(admin?, do: Enum.filter(Keys.list(actor), &(&1.status == "active")), else: []),
       app_names: Map.new(MetriOwl.ProductAnalytics.Query.accessible_apps(actor), &{&1.id, &1.name}),
       host: MetriOwlWeb.PublicURL.base_url()
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    platform = if params["platform"] in @platforms, do: params["platform"], else: "ios"
    candidates = Enum.filter(socket.assigns.keys, &(&1.platform == key_platform(platform)))
    key = Enum.find(candidates, &(&1.id == params["key"])) || List.first(candidates)

    {:noreply, assign(socket, platform: platform, candidates: candidates, key: key)}
  end

  @impl true
  def handle_event("choose_key", %{"key" => id}, socket),
    do: {:noreply, push_patch(socket, to: "/usage/setup?platform=#{socket.assigns.platform}&key=#{id}")}

  defp key_platform("android"), do: "android"
  defp key_platform("macos"), do: "macos"
  defp key_platform("web"), do: "web"
  defp key_platform("other"), do: "other"
  defp key_platform(_), do: "ios"

  defp key_text(%{key: %{key: key}}), do: key
  defp key_text(_), do: "A-SH-…"

  # ------------------------------------------------------------------------------------------------ snippets

  defp web_init(host, key) do
    """
    import { init, trackEvent } from "@aptabase/web";

    init("#{key}", { host: "#{host}", appVersion: "1.0.0" });

    trackEvent("page_view", { page: location.pathname });
    """
  end

  defp web_installation do
    """
    // Optional: a random id per browser, so MetriOwl can count installations and retention.
    const installationId = localStorage.getItem("installation_id") ?? crypto.randomUUID();
    localStorage.setItem("installation_id", installationId);

    trackEvent("signup_started", { installation_id: installationId });
    """
  end

  defp generic_init(host, key) do
    """
    App key: #{key}
    Host:    #{host}
    """
  end

  # ------------------------------------------------------------------------------------------------ MetriOwl SDK

  defp swift_package, do: ~s|.package(url: "#{@metriowl_swift_repo}", from: "0.1.1")|

  defp swift_init(host, key, app_type) do
    """
    import SwiftUI
    import MetriOwl

    @main
    struct #{app_type}: App {
        init() {
            MetriOwl.shared.initialize(
                appKey: "#{key}",
                with: InitOptions(host: "#{host}")
            )
            MetriOwl.shared.trackEvent("app_started")
            FeatureStateReporter.reportIfNeeded()
        }

        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }
    """
  end

  defp swift_events do
    """
    import MetriOwl

    // Own events: snake_case names, values String, Int, Double, Float or Bool.
    // The SDK adds the installation id itself.
    MetriOwl.shared.trackEvent("absence_created", with: ["days": 3, "half_day": false])
    MetriOwl.shared.trackEvent("ai_generation_completed", with: ["duration_ms": 812])

    // Errors: handled (severity "error") or unrecoverable (fatal: true, kind "crash").
    do { try save() } catch {
        MetriOwl.shared.trackError(error)
    }
    """
  end

  defp swift_feature_state do
    """
    import Foundation
    import MetriOwl

    enum FeatureStateReporter {
        static func current() -> [String: Int] {
            [
                "absences": Settings.absencesEnabled ? 1 : 0,
                "expenses": Settings.expensesEnabled ? 1 : 0,
                "ai": Settings.aiEnabled ? 1 : 0,
                "notifications": Settings.notificationsEnabled ? 1 : 0
            ]
        }

        /// On launch and after a feature was switched on or off.
        static func reportIfNeeded(force: Bool = false) {
            let state = current()
            let defaults = UserDefaults.standard
            let changed = (defaults.dictionary(forKey: "analytics.featureState") as? [String: Int]) != state
            let sentAt = defaults.object(forKey: "analytics.featureStateSentAt") as? Date ?? .distantPast
            guard force || changed || Date().timeIntervalSince(sentAt) > 86_400 else { return }

            MetriOwl.shared.trackEvent("feature_state", with: state.mapValues { $0 as Value })
            defaults.set(state, forKey: "analytics.featureState")
            defaults.set(Date(), forKey: "analytics.featureStateSentAt")
        }
    }
    """
  end

  defp gradle_dependency do
    """
    // app/build.gradle.kts
    dependencies {
        implementation("com.github.entttom.metriowl-kotlin:metriowl:0.1.1")
    }
    """
  end

  defp kotlin_init(host, key) do
    """
    import android.app.Application
    import com.metriowl.sdk.InitOptions
    import com.metriowl.sdk.MetriOwl

    class MyApplication : Application() {
        override fun onCreate() {
            super.onCreate()
            MetriOwl.instance.initialize(
                this,
                "#{key}",
                InitOptions(host = "#{host}")
            )
            MetriOwl.instance.trackEvent("app_started")
            FeatureStateReporter.reportIfNeeded(this)
        }
    }
    """
  end

  defp kotlin_events do
    """
    import com.metriowl.sdk.MetriOwl

    // Own events: snake_case names; values String, Int, Long, Double, Float or Boolean (no maps or lists).
    // The SDK adds the installation id itself.
    MetriOwl.instance.trackEvent("absence_created", mapOf("days" to 3, "half_day" to false))
    MetriOwl.instance.trackEvent("ai_generation_completed", mapOf("duration_ms" to 812))

    // Errors: handled (severity "error") or unrecoverable (fatal = true, kind "crash").
    try { save() } catch (e: Exception) {
        MetriOwl.instance.trackError(e)
    }
    """
  end

  defp kotlin_feature_state do
    """
    import android.content.Context
    import com.metriowl.sdk.MetriOwl

    object FeatureStateReporter {
        fun current(): Map<String, Int> = mapOf(
            "absences" to if (Settings.absences) 1 else 0,
            "expenses" to if (Settings.expenses) 1 else 0,
            "ai" to if (Settings.ai) 1 else 0,
            "notifications" to if (Settings.notifications) 1 else 0,
        )

        fun reportIfNeeded(context: Context, force: Boolean = false) {
            val prefs = context.getSharedPreferences("analytics", Context.MODE_PRIVATE)
            val state = current()
            val encoded = state.entries.sortedBy { it.key }.joinToString(",") { "${it.key}=${it.value}" }
            val due = System.currentTimeMillis() - prefs.getLong("featureStateSentAt", 0) > 86_400_000
            if (!force && !due && prefs.getString("featureState", null) == encoded) return

            MetriOwl.instance.trackEvent("feature_state", state)
            prefs.edit().putString("featureState", encoded)
                .putLong("featureStateSentAt", System.currentTimeMillis()).apply()
        }
    }
    """
  end

  # ------------------------------------------------------------------------------------------------ Aptabase SDK (alternative)

  defp apt_swift_package, do: ~s|.package(url: "#{@swift_repo}.git", from: "0.4.0")|

  defp apt_swift_init(host, key, app_type) do
    """
    import SwiftUI
    import Aptabase

    @main
    struct #{app_type}: App {
        init() {
            Aptabase.shared.initialize(
                appKey: "#{key}",
                with: InitOptions(host: "#{host}")
            )
            Analytics.track("app_started")
            FeatureStateReporter.reportIfNeeded()
        }

        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }
    """
  end

  defp swift_installation_id do
    """
    import Foundation

    /// Random id of this installation: stored locally, excluded from backups,
    /// never derived from device or account data, not shared with other apps.
    enum InstallationID {
        private static var url: URL {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return dir.appendingPathComponent("analytics-installation-id")
        }

        static var current: String {
            if let data = try? Data(contentsOf: url),
               let id = String(data: data, encoding: .utf8), !id.isEmpty {
                return id
            }
            let id = UUID().uuidString.lowercased()
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? Data(id.utf8).write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var file = url
            try? file.setResourceValues(values)
            return id
        }

        /// Forget the id (analytics turned off, reset requested).
        static func reset() { try? FileManager.default.removeItem(at: url) }
    }
    """
  end

  defp swift_wrapper do
    """
    import Aptabase

    enum Analytics {
        /// Bind this to the user's analytics setting.
        static var isEnabled = true

        static func track(_ name: String, _ props: [String: Value] = [:]) {
            guard isEnabled else { return }
            var all = props
            all["installation_id"] = InstallationID.current
            Aptabase.shared.trackEvent(name, with: all)
        }
    }

    // Own events: snake_case names, values String, Int, Double or Bool.
    Analytics.track("absence_created", ["days": 3, "half_day": false])
    Analytics.track("ai_generation_completed", ["duration_ms": 812])
    """
  end

  defp apt_swift_feature_state do
    """
    import Foundation

    enum FeatureStateReporter {
        static func current() -> [String: Int] {
            [
                "absences": Settings.absencesEnabled ? 1 : 0,
                "expenses": Settings.expensesEnabled ? 1 : 0,
                "ai": Settings.aiEnabled ? 1 : 0,
                "notifications": Settings.notificationsEnabled ? 1 : 0
            ]
        }

        /// On launch and after a feature was switched on or off.
        static func reportIfNeeded(force: Bool = false) {
            let state = current()
            let defaults = UserDefaults.standard
            let changed = (defaults.dictionary(forKey: "analytics.featureState") as? [String: Int]) != state
            let sentAt = defaults.object(forKey: "analytics.featureStateSentAt") as? Date ?? .distantPast
            guard force || changed || Date().timeIntervalSince(sentAt) > 86_400 else { return }

            Analytics.track("feature_state", state.mapValues { $0 as Value })
            defaults.set(state, forKey: "analytics.featureState")
            defaults.set(Date(), forKey: "analytics.featureStateSentAt")
        }
    }
    """
  end

  defp swift_flags(host, key) do
    """
    import Foundation

    struct Flag: Decodable { let key: String; let value: String }

    func loadFlags() async -> [String: String] {
        var request = URLRequest(url: URL(string: "#{host}/api/v0/feature-flags")!)
        request.setValue("#{key}", forHTTPHeaderField: "App-Key")
        #if DEBUG
        request.url = URL(string: "#{host}/api/v0/feature-flags?environment=debug")!
        #endif
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let flags = try? JSONDecoder().decode([Flag].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: flags.map { ($0.key, $0.value) })
    }
    """
  end

  defp gradle_repo do
    """
    // settings.gradle.kts
    dependencyResolutionManagement {
        repositories {
            google()
            mavenCentral()
            maven { url = uri("https://www.jitpack.io") }
        }
    }
    """
  end

  defp apt_gradle_dependency do
    """
    // app/build.gradle.kts
    dependencies {
        implementation("com.github.aptabase:aptabase-kotlin:0.1.0")
    }
    """
  end

  defp apt_kotlin_init(host, key) do
    """
    import android.app.Application
    import com.aptabase.Aptabase
    import com.aptabase.InitOptions

    class MyApplication : Application() {
        override fun onCreate() {
            super.onCreate()
            Aptabase.instance.initialize(
                applicationContext,
                "#{key}",
                InitOptions(host = "#{host}")
            )
            Analytics.init(this)
            Analytics.track("app_started")
            FeatureStateReporter.reportIfNeeded(this)
        }
    }
    """
  end

  defp kotlin_installation_id do
    """
    import android.content.Context
    import java.io.File
    import java.util.UUID

    /** Random id of this installation; noBackupFilesDir keeps it out of Auto Backup. */
    object InstallationId {
        private fun file(context: Context) = File(context.noBackupFilesDir, "analytics-installation-id")

        fun get(context: Context): String {
            val f = file(context)
            if (f.exists()) f.readText().trim().takeIf { it.isNotEmpty() }?.let { return it }
            val id = UUID.randomUUID().toString()
            f.writeText(id)
            return id
        }

        fun reset(context: Context) { file(context).delete() }
    }
    """
  end

  defp kotlin_wrapper do
    """
    import android.content.Context
    import com.aptabase.Aptabase

    object Analytics {
        @Volatile var enabled = true   // bind to the user's analytics setting
        private lateinit var installationId: String

        fun init(context: Context) { installationId = InstallationId.get(context) }

        fun track(name: String, props: Map<String, Any> = emptyMap()) {
            if (!enabled) return
            Aptabase.instance.trackEvent(name, props + ("installation_id" to installationId))
        }
    }

    // Own events: snake_case names; values String, Int, Long, Double or Boolean (no maps or lists).
    Analytics.track("absence_created", mapOf("days" to 3, "half_day" to false))
    """
  end

  defp apt_kotlin_feature_state do
    """
    import android.content.Context

    object FeatureStateReporter {
        fun current(): Map<String, Int> = mapOf(
            "absences" to if (Settings.absences) 1 else 0,
            "expenses" to if (Settings.expenses) 1 else 0,
            "ai" to if (Settings.ai) 1 else 0,
            "notifications" to if (Settings.notifications) 1 else 0,
        )

        fun reportIfNeeded(context: Context, force: Boolean = false) {
            val prefs = context.getSharedPreferences("analytics", Context.MODE_PRIVATE)
            val state = current()
            val encoded = state.entries.sortedBy { it.key }.joinToString(",") { "${it.key}=${it.value}" }
            val due = System.currentTimeMillis() - prefs.getLong("featureStateSentAt", 0) > 86_400_000
            if (!force && !due && prefs.getString("featureState", null) == encoded) return

            Analytics.track("feature_state", state)
            prefs.edit().putString("featureState", encoded)
                .putLong("featureStateSentAt", System.currentTimeMillis()).apply()
        }
    }
    """
  end

  defp kotlin_flags(host, key) do
    """
    import java.net.HttpURLConnection
    import java.net.URL
    import org.json.JSONArray

    /** Call from a background thread or coroutine (Dispatchers.IO). */
    fun loadFlags(debug: Boolean): Map<String, String> = runCatching {
        val env = if (debug) "?environment=debug" else ""
        val conn = URL("#{host}/api/v0/feature-flags$env").openConnection() as HttpURLConnection
        conn.setRequestProperty("App-Key", "#{key}")
        val array = JSONArray(conn.inputStream.bufferedReader().use { it.readText() })
        (0 until array.length()).associate {
            val flag = array.getJSONObject(it)
            flag.getString("key") to flag.getString("value")
        }
    }.getOrDefault(emptyMap())
    """
  end

  # ------------------------------------------------------------------------------------------------ view

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :code, :string, required: true
  attr :note, :string, default: nil

  defp code_block(assigns) do
    ~H"""
    <figure class="paCodeBlock" id={@id}>
      <figcaption>
        <span>{@title}</span>
        <SettingsComponents.copy_button
          id={"#{@id}-copy"}
          text={@code}
          label={dgettext("product_analytics", "Copy")}
          copied_label={dgettext("product_analytics", "Copied")}
          failed_label={dgettext("product_analytics", "Copy failed")}
          class="button ghost sm"
        />
      </figcaption>
      <pre class="paCode"><code>{@code}</code></pre>
      <p :if={@note} class="fieldHint">{@note}</p>
    </figure>
    """
  end

  attr :n, :integer, required: true
  attr :title, :string, required: true
  attr :id, :string, required: true
  slot :inner_block, required: true

  defp step(assigns) do
    ~H"""
    <section class="sxSection paStep" aria-labelledby={@id}>
      <h2 class="paStepTitle" id={@id}><span class="paStepNo" aria-hidden="true">{@n}</span>{@title}</h2>
      <div class="paStepBody">{render_slot(@inner_block)}</div>
    </section>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        key_value: key_text(assigns),
        tabs:
          for {p, label} <- [
                {"ios", "iOS / iPadOS"},
                {"macos", "macOS"},
                {"android", "Android"},
                {"web", "Web"},
                {"other", dgettext("product_analytics", "Other SDKs")}
              ] do
            %{key: p, label: label, href: "/usage/setup?platform=#{p}"}
          end,
        swift?: assigns.platform in ["ios", "macos"],
        native?: assigns.platform in ["ios", "macos", "android"],
        web_repo: @web_repo,
        other_sdks: @other_sdks,
        swift_repo: @swift_repo,
        metriowl_swift_repo: @metriowl_swift_repo,
        metriowl_kotlin_repo: @metriowl_kotlin_repo,
        kotlin_repo: @kotlin_repo
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <div class="ixPage sxPage paPage">
        <.page_header
          title={dgettext("product_analytics", "Add the SDK")}
          back={%{href: "/usage", label: dgettext("product_analytics", "Product analytics")}}
          description={
            dgettext(
              "product_analytics",
              "Your app sends usage events with the MetriOwl SDK – Swift for iPhone, iPad and Mac, Kotlin for Android. You set the app key and this server as host. Web and other platforms use the Aptabase SDKs, which MetriOwl stays compatible with. Every step below can be copied."
            )
          }
        />
        <.tabs items={@tabs} current={@platform} label={dgettext("product_analytics", "Platform")} />

        <.step n={1} id="setup-key" title={dgettext("product_analytics", "Get the app key")}>
          <%= cond do %>
            <% @is_admin and @candidates != [] -> %>
              <form id="setup-key-form" phx-change="choose_key" class="paInline">
                <label for="setup-key-select">{dgettext("product_analytics", "Key")}</label>
                <select id="setup-key-select" name="key">
                  <option :for={k <- @candidates} value={k.id} selected={@key && k.id == @key.id}>
                    {Map.get(@app_names, k.app_id, k.app_id)}{if k.label, do: " · #{k.label}"}
                  </option>
                </select>
              </form>
              <p class="fieldHint">
                <code class="admMono">{@key_value}</code>
                · {dgettext("product_analytics", "The snippets below use this key.")}
              </p>
            <% @is_admin -> %>
              <p>
                {dgettext("product_analytics", "There is no active key for this platform yet.")}
                <.link navigate="/settings/usage#usage-keys">{dgettext("product_analytics", "Create a key")}</.link>
              </p>
            <% true -> %>
              <p>
                {dgettext(
                  "product_analytics",
                  "Ask an administrator for the app key of your app (Settings → Product analytics). Replace A-SH-… in the snippets with it."
                )}
              </p>
          <% end %>
          <p class="fieldHint">
            {dgettext(
              "product_analytics",
              "The key is built into the app and therefore public: it can only send events of this app, never read data."
            )}
          </p>
        </.step>

        <%= if !@native? do %>
          <.web_steps :if={@platform == "web"} host={@host} key_value={@key_value} web_repo={@web_repo} />
          <.other_steps :if={@platform == "other"} host={@host} key_value={@key_value} sdks={@other_sdks} />
        <% else %>
          <.step n={2} id="setup-install" title={dgettext("product_analytics", "Add the MetriOwl SDK to the app")}>
            <%= if @swift? do %>
              <p>
                {dgettext("product_analytics", "MetriOwl SDK:")}
                <a href={@metriowl_swift_repo} target="_blank" rel="noopener noreferrer">metriowl-swift</a>
                {dgettext(
                  "product_analytics",
                  "(MIT licence). It needs Swift 6.2 and iOS, iPadOS or macOS 26 or later. In Xcode: File → Add Package Dependencies… and enter the URL, version 0.1.1 or later. Add the product MetriOwl to your app target."
                )}
              </p>
              <.code_block
                id="setup-spm-url"
                title={dgettext("product_analytics", "Package URL")}
                code={@metriowl_swift_repo}
              />
              <.code_block id="setup-spm" title="Package.swift" code={swift_package()} />
            <% else %>
              <p>
                {dgettext("product_analytics", "MetriOwl SDK:")}
                <a href={@metriowl_kotlin_repo} target="_blank" rel="noopener noreferrer">metriowl-kotlin</a>
                {dgettext(
                  "product_analytics",
                  "(MIT licence), distributed through JitPack, minSdk 26. It needs the INTERNET permission, which it adds itself."
                )}
              </p>
              <.code_block id="setup-gradle-repo" title="settings.gradle.kts" code={gradle_repo()} />
              <.code_block id="setup-gradle-dep" title="app/build.gradle.kts" code={gradle_dependency()} />
            <% end %>
          </.step>

          <.step n={3} id="setup-init" title={dgettext("product_analytics", "Initialise with this server")}>
            <p class="fieldHint">{dgettext("product_analytics", "Host")}: <code class="admMono">{@host}</code></p>
            <.code_block
              :if={@swift?}
              id="setup-init-swift"
              title={if @platform == "macos", do: "MacApp.swift", else: "App.swift"}
              code={swift_init(@host, @key_value, if(@platform == "macos", do: "MyMacApp", else: "MyApp"))}
              note={
                if @platform == "macos",
                  do:
                    dgettext(
                      "product_analytics",
                      "Sandboxed Mac apps need App Sandbox → Outgoing Connections (Client)."
                    ),
                  else: nil
              }
            />
            <.code_block
              :if={!@swift?}
              id="setup-init-kotlin"
              title="MyApplication.kt"
              code={kotlin_init(@host, @key_value)}
              note={
                dgettext(
                  "product_analytics",
                  "Register the class in AndroidManifest.xml: <application android:name=\".MyApplication\" …>."
                )
              }
            />
          </.step>

          <.step n={4} id="setup-installation" title={dgettext("product_analytics", "Events, errors and installation id")}>
            <p>
              {dgettext(
                "product_analytics",
                "The SDK creates a random installation id on first use, keeps it out of backups and adds it to every event itself – you do not need a wrapper. Errors are reported with trackError."
              )}
            </p>
            <.code_block :if={@swift?} id="setup-events-swift" title="Events.swift" code={swift_events()} />
            <.code_block :if={!@swift?} id="setup-events-kotlin" title="Events.kt" code={kotlin_events()} />
            <p class="fieldHint">
              {dgettext(
                "product_analytics",
                "Never send personal data (names, e-mail addresses, free text). At most 50 properties per event, strings up to 500 characters. Errors are stored only if an administrator linked the key to a telemetry source of the app."
              )}
            </p>
            <p class="fieldHint">
              {dgettext(
                "product_analytics",
                "Coming from the Aptabase SDK with the wrapper below? Use the same app key: the MetriOwl SDK reads the installation id file of the wrapper (analytics-installation-id), so installations keep counting without a gap. Remove the wrapper and the Aptabase dependency. If you stored the id elsewhere, pass it once with InitOptions(installationId:)."
              )}
            </p>
          </.step>

          <.step n={5} id="setup-features" title={dgettext("product_analytics", "Feature state (optional)")}>
            <p>
              {dgettext(
                "product_analytics",
                "Report the complete state of your features as feature_state with 1 or 0 – on the first launch, after every change and at most once a day. Define the same keys under Settings → Product analytics → Features."
              )}
            </p>
            <.code_block
              :if={@swift?}
              id="setup-state-swift"
              title="FeatureStateReporter.swift"
              code={swift_feature_state()}
            />
            <.code_block
              :if={!@swift?}
              id="setup-state-kotlin"
              title="FeatureStateReporter.kt"
              code={kotlin_feature_state()}
            />
          </.step>

          <.step n={6} id="setup-flags" title={dgettext("product_analytics", "Feature flags (optional)")}>
            <p>
              {dgettext(
                "product_analytics",
                "The SDKs have no flag API; read the flags you define under Settings → Product analytics → Feature flags with a plain request."
              )}
            </p>
            <.code_block :if={@swift?} id="setup-flags-swift" title="Flags.swift" code={swift_flags(@host, @key_value)} />
            <.code_block :if={!@swift?} id="setup-flags-kotlin" title="Flags.kt" code={kotlin_flags(@host, @key_value)} />
          </.step>

          <.step n={7} id="setup-check" title={dgettext("product_analytics", "Check that it works")}>
            <ol class="paChecklist">
              <li>
                {dgettext("product_analytics", "Start a debug build and use the app for a moment.")}
                {dgettext(
                  "product_analytics",
                  "Debug builds send every 2 seconds, release builds every 60 seconds and when the app goes to the background."
                )}
              </li>
              <li>
                {dgettext("product_analytics", "Open the live view with “Include debug builds”:")}
                <.link navigate="/usage?tab=live&debug=1">{dgettext("product_analytics", "Live view")}</.link>
              </li>
              <li>
                {dgettext("product_analytics", "In the overview, “Active installations” must show a number, not “—”.")}
              </li>
              <li>
                {dgettext(
                  "product_analytics",
                  "Nothing arrives? Check the Xcode console or Logcat for “MetriOwl: Failed to send …” – it names the status code and reason."
                )}
              </li>
            </ol>
            <p class="fieldHint">
              {dgettext(
                "product_analytics",
                "Before release: mention the analytics in your privacy notice and the store disclosures (Apple App Privacy: product interaction; Google Play data safety: app interactions)."
              )}
            </p>
          </.step>

          <.step n={8} id="setup-support" title={dgettext("product_analytics", "In-app support, announcements and push")}>
            <p>
              {dgettext(
                "product_analytics",
                "The same MetriOwl SDK also brings an in-app “Help & Feedback” chat, announcements and push notifications through the optional modules MetriOwlSupport and MetriOwlSupportUI (Android: metriowl-support and metriowl-support-ui). They use the same app key. Switch them on and configure them in the support settings:"
              )}
              <.link :if={@is_admin} navigate="/settings/in-app-support">
                {dgettext("product_analytics", "In-app support")}
              </.link>
              <span :if={!@is_admin}>{dgettext("product_analytics", "Settings → In-app support (administrators).")}</span>
            </p>
          </.step>

          <.step n={9} id="setup-aptabase" title={dgettext("product_analytics", "Alternative: the Aptabase SDK")}>
            <p>
              {dgettext(
                "product_analytics",
                "The official, unmodified Aptabase SDK keeps working, because MetriOwl stays Aptabase-compatible. Use it only if your app must run on an OS older than iOS or macOS 26 or if you do not want the MetriOwl SDK. It has no support modules, and the Kotlin SDK has no error reporting. You write the installation id wrapper yourself."
              )}
            </p>
            <details class="paAlt" id="setup-aptabase-details">
              <summary>{dgettext("product_analytics", "Show the Aptabase SDK setup")}</summary>
              <%= if @swift? do %>
                <p>
                  {dgettext("product_analytics", "Official SDK:")}
                  <a href={@swift_repo} target="_blank" rel="noopener noreferrer">aptabase-swift</a>
                  {dgettext("product_analytics", "(MIT licence), version 0.4.0 or later.")}
                </p>
                <.code_block id="setup-apt-spm" title="Package.swift" code={apt_swift_package()} />
                <.code_block
                  id="setup-apt-init-swift"
                  title={if @platform == "macos", do: "MacApp.swift", else: "App.swift"}
                  code={apt_swift_init(@host, @key_value, if(@platform == "macos", do: "MyMacApp", else: "MyApp"))}
                />
                <.code_block id="setup-id-swift" title="InstallationID.swift" code={swift_installation_id()} />
                <.code_block id="setup-wrapper-swift" title="Analytics.swift" code={swift_wrapper()} />
                <.code_block id="setup-apt-state-swift" title="FeatureStateReporter.swift" code={apt_swift_feature_state()} />
              <% else %>
                <p>
                  {dgettext("product_analytics", "Official SDK:")}
                  <a href={@kotlin_repo} target="_blank" rel="noopener noreferrer">aptabase-kotlin</a>
                  {dgettext("product_analytics", "(MIT licence), distributed through JitPack.")}
                </p>
                <.code_block id="setup-apt-gradle-dep" title="app/build.gradle.kts" code={apt_gradle_dependency()} />
                <.code_block id="setup-apt-init-kotlin" title="MyApplication.kt" code={apt_kotlin_init(@host, @key_value)} />
                <.code_block id="setup-id-kotlin" title="InstallationId.kt" code={kotlin_installation_id()} />
                <.code_block id="setup-wrapper-kotlin" title="Analytics.kt" code={kotlin_wrapper()} />
                <.code_block
                  id="setup-apt-state-kotlin"
                  title="FeatureStateReporter.kt"
                  code={apt_kotlin_feature_state()}
                />
              <% end %>
            </details>
          </.step>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  attr :host, :string, required: true
  attr :key_value, :string, required: true
  attr :web_repo, :string, required: true

  defp web_steps(assigns) do
    ~H"""
    <.step n={2} id="setup-install" title={dgettext("product_analytics", "Add the SDK to the web app")}>
      <p>
        {dgettext("product_analytics", "Official SDK:")}
        <a href={@web_repo} target="_blank" rel="noopener noreferrer">@aptabase/web</a>
        {dgettext("product_analytics", "(MIT licence), for browsers, browser extensions and single-page apps.")}
      </p>
      <.code_block id="setup-npm" title={dgettext("product_analytics", "Terminal")} code="npm install @aptabase/web" />
    </.step>
    <.step n={3} id="setup-init" title={dgettext("product_analytics", "Initialise with this server")}>
      <p class="fieldHint">{dgettext("product_analytics", "Host")}: <code class="admMono">{@host}</code></p>
      <.code_block id="setup-init-web" title="main.js" code={web_init(@host, @key_value)} />
      <p class="fieldHint">
        {dgettext(
          "product_analytics",
          "MetriOwl answers the browser's CORS requests for every origin. Operating system and browser come from the User-Agent, which is not stored. Debug mode is on for localhost."
        )}
      </p>
    </.step>
    <.step n={4} id="setup-installation" title={dgettext("product_analytics", "Installation id (optional)")}>
      <.code_block id="setup-installation-web" title="analytics.js" code={web_installation()} />
      <p class="fieldHint">
        {dgettext(
          "product_analytics",
          "Without it MetriOwl counts daily users (from a daily hash) and sessions, but no installations or retention. A stored id may need consent under the ePrivacy rules of your country."
        )}
      </p>
    </.step>
    <.step n={5} id="setup-check" title={dgettext("product_analytics", "Check that it works")}>
      <p>
        {dgettext("product_analytics", "Open the app on localhost and look at the live view for debug builds:")}
        <.link navigate="/usage?tab=live&debug=only">{dgettext("product_analytics", "Live view")}</.link>
      </p>
    </.step>
    """
  end

  attr :host, :string, required: true
  attr :key_value, :string, required: true
  attr :sdks, :list, required: true

  defp other_steps(assigns) do
    ~H"""
    <.step n={2} id="setup-other" title={dgettext("product_analytics", "Use any Aptabase SDK")}>
      <p>
        {dgettext(
          "product_analytics",
          "MetriOwl speaks the Aptabase protocol, so the other official SDKs can send here too: initialise them with the app key and this server as host, as described in their guides. They were not tested with MetriOwl."
        )}
      </p>
      <.code_block
        id="setup-other-values"
        title={dgettext("product_analytics", "Values")}
        code={generic_init(@host, @key_value)}
      />
      <ul class="paChecklist">
        <li :for={{name, url} <- @sdks}>
          <a href={url} target="_blank" rel="noopener noreferrer">{name}</a>
        </li>
      </ul>
    </.step>
    """
  end
end
