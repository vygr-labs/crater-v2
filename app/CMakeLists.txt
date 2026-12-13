# crater (executable)
#
# Thin shell that wires the QML UI to crater-core engine services.

qt_add_executable(crater
    src/main.cpp
    src/ClipboardService.cpp
    src/ClipboardService.h
    src/FileDialogService.cpp
    src/FileDialogService.h
    # What the console draws with, for Settings > Diagnostics and the notice
    # after a GPU driver crash moved it to OpenGL (StartupGuard.h).
    src/GraphicsStatus.cpp
    src/GraphicsStatus.h
    src/LogReportService.cpp
    src/NewerDataDialog.cpp
    src/NewerDataDialog.h
    src/LogReportService.h
    src/SingleInstance.cpp
    src/SingleInstance.h
    src/TextContextMenu.cpp
    src/TextContextMenu.h
    # First-launch splash while the one-time Bible import runs.
    src/StartupGuard.cpp
    src/StartupGuard.h
    src/StartupSplash.cpp
    src/StartupSplash.h
    # In-app updates — checks GitHub releases, verifies a SHA-256, and hands
    # the installer to the OS. App layer for the same reason as
    # LogReportService: it needs Qt6::Network and QProcess, neither of which
    # crater-core links. See docs/auto-update.md.
    src/UpdateService.cpp
    src/UpdateService.h
    # Opt-in anonymous usage numbers (Settings > Diagnostics). Network, so
    # app layer like the two above.
    src/UsageService.cpp
    src/UsageService.h
    src/VideoThumbnailer.cpp
    src/VideoThumbnailer.h
    src/MediaPlaybackService.cpp
    src/MediaPlaybackService.h
    # QML-creatable per-URL transport view (play state, position, seek) over
    # MediaPlaybackService's shared players. Drives the Live / Preview video
    # controls in MediaTransportBar.qml.
    src/MediaTransport.cpp
    src/MediaTransport.h
    src/NdiService.cpp
    src/NdiService.h
    src/NdiAbi.h
    src/NdiRenderer.cpp
    src/NdiRenderer.h
    src/NdiRuntime.h
    src/NdiSender.cpp
    src/NdiSender.h
    src/RichTextHelper.cpp
    src/RichTextHelper.h
    # Restores OS window management (Win+Arrow snapping, the taskbar
    # window menu) that Qt::FramelessWindowHint takes away on Windows.
    # Compiles to nothing on other platforms.
    src/WindowChrome.cpp
    src/WindowChrome.h
    # Keeps the projection stacked under the console when both share a
    # display (Settings > Projection, behind the console). Win32 z-order
    # rules Qt flags cannot express. Inert on other platforms.
    src/ProjectionLayering.cpp
    src/ProjectionLayering.h
    # UI localization runtime — loads crater_<code>.qm catalogs and swaps the
    # language live (QTranslator + QQmlEngine::retranslate). App layer because
    # live retranslation needs the engine; crater-core stays Quick-free (§1).
    src/TranslationService.cpp
    src/TranslationService.h
    # PDF page rendering bridge: turns image://pdfpage/<id>?page=...&cx=...
    # URLs into rasterized QImages via crater::MediaService. Sits in the app
    # target rather than crater-core because QQuickAsyncImageProvider is part
    # of Qt6::Quick — and crater-core stays Quick-free per ARCHITECTURE.md §1.
    src/PdfPageImageProvider.cpp
    src/PdfPageImageProvider.h
    # BrowserCast (removable feature) — serves the projection to a TV's web
    # browser. Self-contained; see app/src/BrowserCastService.h for removal.
    src/BrowserCastService.cpp
    src/BrowserCastService.h
)

# Windows .exe icon. The .rc file lives in qt/packaging/ alongside the
# Inno Setup script so all installer-adjacent assets sit under one
# directory. Adding it to the target's sources causes CMake to invoke
# the platform's resource compiler (rc.exe under MSVC, windres under
# MinGW) and link the resulting .res into crater.exe — making the
# Crater mark show up in File Explorer, on the start-menu shortcut,
# and on the taskbar before QML loads. Non-Windows platforms ignore
# this entirely.
# The .rc is generated from crater.rc.in so its version block carries
# project()'s version, and its icon path is absolute because the generated
# file lives in the build tree.
if(WIN32)
    set(CRATER_ICO "${CMAKE_CURRENT_SOURCE_DIR}/../packaging/crater.ico")
    file(TO_CMAKE_PATH "${CRATER_ICO}" CRATER_ICO)
    configure_file(${CMAKE_CURRENT_SOURCE_DIR}/../packaging/crater.rc.in
                   ${CMAKE_CURRENT_BINARY_DIR}/crater.rc @ONLY)
    target_sources(crater PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/crater.rc)
endif()

# Mark singletons before qt_add_qml_module so the metadata is honored.
# AppState joins Theme, LucideIcons, and Workspaces as a singleton — it
# holds all transient UI state and is bound from every panel/dialog.
set_source_files_properties(
    qml/Theme.qml
    qml/LucideIcons.qml
    qml/Workspaces.qml
    qml/AppState.qml
    qml/SearchFormat.qml
    qml/StageTimer.qml
    qml/StageMessage.qml
    qml/LiveMessages.qml
    PROPERTIES QT_QML_SINGLETON_TYPE TRUE
)

qt_add_qml_module(crater
    URI Crater
    VERSION 1.0
    QML_FILES
        # ── Entry point + global state ────────────────────────────────
        qml/Main.qml
        qml/AppState.qml
        qml/Theme.qml
        qml/LucideIcons.qml
        qml/Workspaces.qml
        qml/SearchFormat.qml
        qml/StageTimer.qml
        qml/StageMessage.qml
        qml/LiveMessages.qml
        qml/ModalLayer.qml
        qml/GlobalSearchOverlay.qml
        qml/ProjectionWindow.qml
        qml/OutputWindow.qml
        qml/NdiCanvas.qml

        # ── Reusable control atoms ────────────────────────────────────
        qml/controls/AppIcon.qml
        qml/controls/DigitField.qml
        qml/controls/LineField.qml
        qml/controls/AppScrollBar.qml
        qml/controls/AppHScrollBar.qml
        qml/controls/HWheelArea.qml
        qml/controls/DirectWheel.qml
        qml/controls/IconButton.qml
        qml/controls/Badge.qml
        qml/controls/ElidedText.qml
        qml/controls/EmptyState.qml
        qml/controls/Monitor.qml
        qml/controls/PaneHeader.qml
        qml/controls/GhostButton.qml
        qml/controls/PrimaryButton.qml
        qml/controls/PillButton.qml
        qml/controls/SearchBar.qml
        qml/controls/TabSearchBar.qml
        qml/controls/PopoverMenu.qml
        qml/controls/MenuRow.qml
        qml/controls/RightClickArea.qml
        qml/controls/ScheduleDragSource.qml
        qml/controls/ToggleSwitch.qml
        qml/controls/SelectChip.qml
        qml/controls/Combobox.qml
        qml/controls/SelectCheck.qml
        qml/controls/SelectionBar.qml
        qml/controls/SelectModeToggle.qml
        qml/controls/CheckRow.qml
        qml/controls/PanelSplitter.qml
        qml/controls/CollapsedRail.qml

        # ── Theme-rendering components (shared by ProjectionWindow,
        #    ThemesTab tiles, and the theme editor canvas) ─────────────
        qml/components/ProjectionScene.qml
        qml/components/StageScene.qml
        qml/components/ProjectionContentLayer.qml
        qml/components/ThemedNodeGraph.qml
        qml/components/NodeMotion.qml
        qml/components/NodeRenderer.qml
        qml/components/GradientFill.qml
        qml/components/CroppableMediaPreview.qml
        qml/components/MediaBackgroundLoader.qml
        qml/components/MediaMonitor.qml
        qml/components/ThemedMonitor.qml
        qml/components/MediaTransportBar.qml
        qml/components/ThemePreview.qml
        qml/components/LayoutStrip.qml
        qml/components/LogoView.qml
        qml/components/LiveOverlayLayer.qml
        qml/components/OverlayBackdrop.qml
        qml/components/LyricSectionEditor.qml
        qml/components/LyricsToolbar.qml
        qml/components/RawLyricsEditor.qml
        qml/components/EditorViewToggle.qml
        qml/components/ColorPicker.qml
        qml/components/ColorPickerPopover.qml
        qml/components/TextBoxMenu.qml
        qml/components/ColorSwatchInput.qml
        qml/components/MediaPickerPopover.qml
        qml/components/ConfirmationOverlay.qml
        qml/components/LibrarySelection.qml

        # ── Theme editor workspace + editor child components ─────────
        qml/workspaces/ThemeEditorWorkspace.qml
        qml/workspaces/editor/EditorHeader.qml
        qml/workspaces/editor/EditorToolbar.qml
        qml/workspaces/editor/EditorFooter.qml
        qml/workspaces/editor/EditorCanvas.qml
        qml/workspaces/editor/NodeDelegate.qml
        qml/workspaces/editor/ResizeHandle.qml
        qml/workspaces/editor/RotateHandle.qml
        qml/workspaces/editor/SkewHandle.qml
        qml/workspaces/editor/MeasurementOverlay.qml
        qml/workspaces/editor/LayoutRail.qml
        qml/workspaces/editor/LayersPanel.qml
        qml/workspaces/editor/PropertiesPanel.qml
        qml/workspaces/editor/AccordionSection.qml
        qml/workspaces/editor/TransformProperties.qml
        qml/workspaces/editor/TextPropertiesContent.qml
        qml/workspaces/editor/ContainerPropertiesContent.qml
        qml/workspaces/editor/MotionProperties.qml
        qml/workspaces/editor/inputs/NumericInput.qml
        qml/workspaces/editor/inputs/SimpleSlider.qml
        qml/workspaces/editor/inputs/SegmentedControl.qml
        qml/workspaces/editor/inputs/WeightSelect.qml

        # ── Major UI panels ───────────────────────────────────────────
        qml/panels/TitleBar.qml
        qml/panels/TopBar.qml
        qml/panels/SchedulePanel.qml
        qml/panels/PreviewPanel.qml
        qml/panels/LivePanel.qml
        qml/panels/LiveControlsDock.qml
        qml/panels/LibraryTabBar.qml
        qml/panels/LibrarySidebar.qml
        qml/panels/LibraryContent.qml
        qml/panels/LibraryRow.qml
        qml/panels/VersionCard.qml
        qml/panels/ScheduleRow.qml

        # ── Library tab content (lazy-loaded) ─────────────────────────
        qml/tabs/SongsTab.qml
        qml/tabs/ScriptureTab.qml
        qml/tabs/StrongsTab.qml
        qml/tabs/strongs/StrongsDictionaryView.qml
        qml/tabs/strongs/StrongsReaderView.qml
        qml/tabs/MediaTab.qml
        qml/tabs/ThemesTab.qml
        qml/tabs/PresentationsTab.qml

        # ── Modal dialogs ─────────────────────────────────────────────
        qml/dialogs/ModalShell.qml
        qml/dialogs/SettingsDialog.qml
        qml/dialogs/SongEditorDialog.qml
        qml/dialogs/StageDialog.qml
        qml/dialogs/ScheduleItemEditorDialog.qml
        qml/dialogs/NamingDialog.qml
        qml/dialogs/ConfirmDialog.qml
        qml/dialogs/ImportDialog.qml
        qml/dialogs/BibleImportDialog.qml
        qml/dialogs/MediaEditDialog.qml
        qml/dialogs/PresentationEditorDialog.qml
        qml/dialogs/ScheduleDropdownPopover.qml
        qml/dialogs/ExportThemeDialog.qml
        qml/dialogs/BulkExportThemesDialog.qml
        qml/dialogs/AiDesignDialog.qml
        qml/dialogs/ShortcutsDialog.qml
        qml/dialogs/ProfileExportDialog.qml
        qml/dialogs/ScheduleFileDialog.qml
        qml/dialogs/ProfileImportDialog.qml
        qml/dialogs/ProfilePickerDialog.qml
        qml/dialogs/LiveMessagesDialog.qml

        # ── Settings sections ─────────────────────────────────────────
        qml/dialogs/settings/SettingsSectionHeader.qml
        qml/dialogs/settings/SettingRow.qml
        qml/dialogs/settings/AppearanceSection.qml
        qml/dialogs/settings/ProjectionSection.qml
        qml/dialogs/settings/ScriptureSection.qml
        qml/dialogs/settings/SongSection.qml
        qml/dialogs/settings/SearchSection.qml
        qml/dialogs/settings/MediaSection.qml
        qml/dialogs/settings/RemoteControlSection.qml
        qml/dialogs/settings/NdiOutputCard.qml
        qml/dialogs/settings/NdiSection.qml
        qml/dialogs/settings/UpdatesSection.qml
        qml/dialogs/settings/ProfilesSection.qml
        qml/dialogs/settings/DiagnosticsSection.qml
        qml/dialogs/settings/HelpSection.qml
)

# Animated-gradient fragment shader. qt_add_shaders (Qt6::ShaderTools)
# compiles gradient.frag to a Vulkan-flavoured .qsb blob and bundles it as a
# Qt resource, reached from GradientFill.qml as
# `qrc:/crater/shaders/gradient.frag.qsb`. BASE strips the qml/ prefix so the
# resource path is short (PREFIX + path-relative-to-BASE + ".qsb"). This is
# the first shader in the project — no runtime DLL is needed (the .qsb is
# embedded and ShaderEffect ships with Qt6::Quick, already linked).
qt_add_shaders(crater "crater_shaders"
    PREFIX "/crater"
    BASE   "${CMAKE_CURRENT_SOURCE_DIR}/qml"
    FILES  qml/shaders/gradient.frag
           qml/shaders/outline.frag
           qml/shaders/premultiply.frag
)

# Bundle the Lucide icon font and Funnel Sans body font as Qt resources
# (qrc:/fonts/*). main.cpp registers them at startup via QFontDatabase.
qt_add_resources(crater "appfonts"
    PREFIX "/fonts"
    BASE   "${CMAKE_CURRENT_SOURCE_DIR}/resources/fonts"
    FILES
        resources/fonts/lucide.ttf
        resources/fonts/FunnelSans-VariableFont_wght.ttf
)

# Bundle brand assets as Qt resources (qrc:/brand/*). The SVG is the
# design source of truth — used for any in-app rendering; the ICO is
# what QApplication::setWindowIcon loads at startup so Qt windows
# carry the mark on the title bar, taskbar, and alt-tab on every
# platform. The Windows .rc embedded above covers File Explorer and
# pre-launch surfaces; this covers everything once the process is up.
#
# The ICO is single-sourced at qt/packaging/crater.ico (so the .rc and
# the qrc never drift), reached from here via BASE pointing one
# directory up. The SVG lives under resources/brand because it's only
# consumed from inside the app, never by an installer step.
qt_add_resources(crater "appbrand_svg"
    PREFIX "/brand"
    BASE   "${CMAKE_CURRENT_SOURCE_DIR}/resources/brand"
    FILES
        resources/brand/crater.svg
        resources/brand/crater-on-light.svg
        resources/brand/crater-mark.svg
)
qt_add_resources(crater "appbrand_ico"
    PREFIX "/brand"
    BASE   "${CMAKE_CURRENT_SOURCE_DIR}/../packaging"
    FILES
        ../packaging/crater.ico
)

# Bundle the compiled UI translation catalogs (qrc:/i18n/crater_<code>.qm).
# TranslationService loads the operator's chosen catalog by this resource path
# and swaps it live. The hand-reviewable sources are app/i18n/crater_<code>.ts;
# the .qm are produced from them by Qt's lrelease — regenerate after editing a
# .ts with tools/i18n/build_qm.py (see app/i18n/README.md). English is the
# source language and intentionally has no catalog (qsTr renders the literals).
# Any crater_<code>.qm dropped into <AppData>/Crater/translations/ at runtime is
# also picked up by TranslationService, so more languages need no rebuild.
qt_add_resources(crater "appi18n"
    PREFIX "/i18n"
    BASE   "${CMAKE_CURRENT_SOURCE_DIR}/i18n"
    FILES
        i18n/crater_es.qm
        i18n/crater_pt_BR.qm
        i18n/crater_fr.qm
        i18n/crater_de.qm
        i18n/crater_it.qm
        i18n/crater_nl.qm
        i18n/crater_ru.qm
        i18n/crater_uk.qm
        i18n/crater_pl.qm
        i18n/crater_ro.qm
        i18n/crater_zh_CN.qm
        i18n/crater_zh_TW.qm
        i18n/crater_ko.qm
        i18n/crater_ja.qm
        i18n/crater_id.qm
        i18n/crater_fil.qm
        i18n/crater_sw.qm
        i18n/crater_hi.qm
        i18n/crater_vi.qm
        i18n/crater_ar.qm
)

target_link_libraries(crater
    PRIVATE
        Qt6::Quick
        Qt6::QuickControls2
        # Qt6::QuickEffects ships MultiEffect — Qt's built-in drop-shadow /
        # blur effect (Qt 6.5+). Used by NodeRenderer.qml for text-node
        # drop shadows via the `layer.effect` attached property; backdrop
        # blur on container nodes will reuse the same module.
        Qt6::QuickEffects
        # Qt6::Widgets is required for QFileDialog (the native file picker
        # used by FileDialogService). It does not pull QtQuick.Dialogs into
        # the QML runtime — that's a separate, forbidden module.
        Qt6::Widgets
        # Qt6::Multimedia provides MediaPlayer + VideoOutput, used by
        # MediaBackgroundLoader.qml for video backgrounds inside container
        # theme nodes. Linking it also triggers Qt's QML-import deployer
        # to copy the QtMultimedia QML module + its native DLLs.
        Qt6::Multimedia
        # Qt6::GuiPrivate adds the include directories that make
        # `<rhi/qrhi.h>` resolvable. The QRhi classes themselves are
        # publicly accessible since Qt 6.6, but the headers still live
        # under a private include path until Qt reorganises them — until
        # then, linking GuiPrivate is the documented pattern for using
        # them. NdiRenderer needs QRhi for its headless render target
        # and async texture readback.
        Qt6::GuiPrivate
        # BrowserCast (removable feature): QTcpServer / QTcpSocket for the
        # TV-browser server. Qt6Network.dll is already deployed (see the
        # POST_BUILD copy below) — this only adds the compile/link surface.
        Qt6::Network
        Crater::Core
)

set_target_properties(crater PROPERTIES
    WIN32_EXECUTABLE ON
    MACOSX_BUNDLE  ON
    # Pin the runtime output to <build>/ so the exe is at a predictable path
    # regardless of generator (Ninja single-config drops it under the source
    # subdir by default; MSBuild adds a per-config subdir). Keeps `cmake
    # --build && .\build\crater.exe` working across both.
    RUNTIME_OUTPUT_DIRECTORY              "${CMAKE_BINARY_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE      "${CMAKE_BINARY_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG        "${CMAKE_BINARY_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_RELWITHDEBINFO "${CMAKE_BINARY_DIR}"
)

# macOS bundle identity. Left unset, Qt fills the Info.plist with
# placeholders: com.yourcompany.crater, a two-part "0.7" version and no icon
# (issue #21). The identifier matches the organisation domain QSettings
# already uses (tech.voyagerlabs.Crater). crater.icns is rendered from the
# same app icon artwork (crater-icon) as packaging/crater.ico.
if(APPLE)
    set(CRATER_ICNS "${CMAKE_CURRENT_SOURCE_DIR}/../packaging/crater.icns")
    target_sources(crater PRIVATE "${CRATER_ICNS}")
    set_source_files_properties("${CRATER_ICNS}" PROPERTIES
        MACOSX_PACKAGE_LOCATION "Resources")
    set_target_properties(crater PROPERTIES
        MACOSX_BUNDLE_GUI_IDENTIFIER       "tech.voyagerlabs.Crater"
        MACOSX_BUNDLE_BUNDLE_NAME          "Crater"
        MACOSX_BUNDLE_ICON_FILE            "crater.icns"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        MACOSX_BUNDLE_BUNDLE_VERSION       "${PROJECT_VERSION}"
    )
endif()

# Qt's auto-deploy for the build tree copies most Qt-Quick modules but
# does NOT follow recent additions to target_link_libraries (Qt6::Widgets)
# or QML-only imports outside its scanned set (QtMultimedia). Without
# these explicit copies the build-tree exe fails to load silently — the
# Win32 GUI subsystem suppresses the loader error. We keep these narrow
# rather than running full windeployqt because the existing auto-deploy
# already handles everything else.
if(WIN32)
    # Qt6Widgets.dll — pulled in via QFileDialog in FileDialogService.
    add_custom_command(TARGET crater POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:Qt6::Widgets>"
            "$<TARGET_FILE_DIR:crater>"
        COMMENT "Copying Qt6Widgets.dll next to crater.exe"
        VERBATIM)

    # Qt6Multimedia.dll — used by MediaBackgroundLoader.qml (video bgs).
    add_custom_command(TARGET crater POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:Qt6::Multimedia>"
            "$<TARGET_FILE_DIR:crater>"
        COMMENT "Copying Qt6Multimedia.dll next to crater.exe"
        VERBATIM)

    # Qt6Network.dll — Qt6::Multimedia has a runtime dep on Network on
    # Windows (HTTP streaming surfaces). Already deployed by other modules
    # in our case, but the copy_if_different makes the intent explicit
    # and is a no-op when up to date.
    add_custom_command(TARGET crater POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:Qt6::Network>"
            "$<TARGET_FILE_DIR:crater>"
        COMMENT "Copying Qt6Network.dll next to crater.exe"
        VERBATIM)

    # QtMultimedia QML module — Qt's qmlimportscanner doesn't see the
    # `import QtMultimedia` from our QML, so we copy the QML module to the
    # standard <exe>/qml/QtMultimedia/ location (matches windeployqt's
    # layout + Qt's default QML import-path lookup).
    add_custom_command(TARGET crater POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_directory
            "$<TARGET_FILE_DIR:Qt6::Core>/../qml/QtMultimedia"
            "$<TARGET_FILE_DIR:crater>/qml/QtMultimedia"
        COMMENT "Copying QtMultimedia QML module to <exe>/qml/QtMultimedia"
        VERBATIM)

    # QtQuick.Effects QML module — same deployment trick we use for
    # QtMultimedia. MultiEffect (powering text-node drop shadows in
    # NodeRenderer.qml) is loaded via `import QtQuick.Effects`, which
    # Qt's qmlimportscanner can miss on build-tree exes.
    add_custom_command(TARGET crater POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_directory
            "$<TARGET_FILE_DIR:Qt6::Core>/../qml/QtQuick/Effects"
            "$<TARGET_FILE_DIR:crater>/qml/QtQuick/Effects"
        COMMENT "Copying QtQuick.Effects QML module to <exe>/qml/QtQuick/Effects"
        VERBATIM)
endif()

install(TARGETS crater
    BUNDLE  DESTINATION .
    RUNTIME DESTINATION bin
)
