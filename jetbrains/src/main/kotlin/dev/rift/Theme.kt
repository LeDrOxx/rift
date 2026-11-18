package dev.rift

import com.intellij.ide.ui.LafManagerListener
import com.intellij.openapi.Disposable
import com.intellij.openapi.application.ApplicationManager
import com.intellij.openapi.diff.DiffColors
import com.intellij.openapi.editor.colors.CodeInsightColors
import com.intellij.openapi.editor.colors.EditorColors
import com.intellij.openapi.editor.colors.EditorColorsListener
import com.intellij.openapi.editor.colors.EditorColorsManager
import com.intellij.openapi.editor.colors.EditorColorsScheme
import com.intellij.openapi.vcs.FileStatus
import com.intellij.ui.JBColor
import com.intellij.ui.jcef.JBCefBrowser
import com.intellij.util.ui.JBUI
import com.intellij.util.ui.NamedColorUtil
import com.intellij.util.ui.UIUtil
import java.awt.Color
import java.util.Locale

object Theme {
    fun isDark(): Boolean = !JBColor.isBright()

    fun Color.toCss(): String {
        return if (alpha == 255) {
            String.format("#%02x%02x%02x", red, green, blue)
        } else {
            String.format(Locale.US, "rgba(%d, %d, %d, %.3f)", red, green, blue, alpha / 255.0)
        }
    }

    fun generateCss(scheme: EditorColorsScheme = EditorColorsManager.getInstance().globalScheme): String {
        val labelFont = UIUtil.getLabelFont()
        val editorFontName = scheme.editorFontName
        val editorFontSize = scheme.editorFontSize

        val foreground = UIUtil.getLabelForeground().toCss()
        val descriptionForeground = UIUtil.getContextHelpForeground().toCss()
        val errorForeground = NamedColorUtil.getErrorForeground().toCss()
        val warningForeground = (scheme.getAttributes(CodeInsightColors.WARNINGS_ATTRIBUTES)?.foregroundColor
            ?: JBColor(0xE9A700, 0xE9A700)).toCss()
        val linkForeground = JBUI.CurrentTheme.Link.Foreground.ENABLED.toCss()

        val fontFamily = "\"${labelFont.family}\", -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif"
        val fontSize = "${labelFont.size}px"
        val editorFontFamily = "\"$editorFontName\", Menlo, Monaco, 'Courier New', monospace"

        val editorBackground = (scheme.defaultBackground ?: UIUtil.getPanelBackground()).toCss()
        val sideBarBackground = UIUtil.getPanelBackground().toCss()
        val widgetBackground = UIUtil.getPanelBackground().toCss()
        val widgetBorder = JBColor.border().toCss()
        val panelBorder = JBColor.border().toCss()

        val inputBackground = UIUtil.getTextFieldBackground().toCss()
        val inputBorder = JBColor.border().toCss()
        val inputForeground = UIUtil.getTextFieldForeground().toCss()
        val inputPlaceholderForeground = UIUtil.getContextHelpForeground().toCss()

        val listHoverBackground = (JBUI.CurrentTheme.List.Hover.background(true)
            ?: JBColor(Color(0, 0, 0, 16), Color(255, 255, 255, 16))).toCss()
        val toolbarHoverBackground = (JBUI.CurrentTheme.ActionButton.hoverBackground()
            ?: JBUI.CurrentTheme.List.Hover.background(true)
            ?: JBColor(Color(0, 0, 0, 16), Color(255, 255, 255, 16))).toCss()

        val editorInactiveSelection = (scheme.getColor(EditorColors.SELECTION_BACKGROUND_COLOR)
            ?: JBColor(0xd0d0d0, 0x3A3D41)).toCss()
        val textCodeBlockBackground = editorBackground
        val terminalBackground = editorBackground
        val terminalForeground = (scheme.defaultForeground ?: UIUtil.getLabelForeground()).toCss()

        val diffInserted = (scheme.getAttributes(DiffColors.DIFF_INSERTED)?.backgroundColor
            ?: JBColor(Color(0x20, 0xaa, 0x20, 0x30), Color(0x20, 0xaa, 0x20, 0x30))).toCss()
        val diffRemoved = (scheme.getAttributes(DiffColors.DIFF_DELETED)?.backgroundColor
            ?: JBColor(Color(0xaa, 0x20, 0x20, 0x30), Color(0xaa, 0x20, 0x20, 0x30))).toCss()

        val gitAdded = (FileStatus.ADDED.color ?: JBColor(0x2cbe4e, 0x2cbe4e)).toCss()
        val gitModified = (FileStatus.MODIFIED.color ?: JBColor(0x005cc5, 0x4896f0)).toCss()
        val gitDeleted = (FileStatus.DELETED.color ?: JBColor(0xcb2431, 0xcb2431)).toCss()
        val testingPassed = JBColor(0x73c991, 0x73c991).toCss()

        return """
            :root {
              --vscode-foreground: $foreground;
              --vscode-descriptionForeground: $descriptionForeground;
              --vscode-errorForeground: $errorForeground;
              --vscode-editorWarning-foreground: $warningForeground;
              --vscode-textLink-foreground: $linkForeground;
              --vscode-font-family: $fontFamily;
              --vscode-font-size: $fontSize;
              --vscode-editor-font-family: $editorFontFamily;
              --vscode-editor-background: $editorBackground;
              --vscode-sideBar-background: $sideBarBackground;
              --vscode-editorWidget-background: $widgetBackground;
              --vscode-editorWidget-border: $widgetBorder;
              --vscode-widget-border: $widgetBorder;
              --vscode-panel-border: $panelBorder;
              --vscode-input-background: $inputBackground;
              --vscode-input-border: $inputBorder;
              --vscode-input-foreground: $inputForeground;
              --vscode-input-placeholderForeground: $inputPlaceholderForeground;
              --vscode-list-hoverBackground: $listHoverBackground;
              --vscode-toolbar-hoverBackground: $toolbarHoverBackground;
              --vscode-editor-inactiveSelectionBackground: $editorInactiveSelection;
              --vscode-textCodeBlock-background: $textCodeBlockBackground;
              --vscode-terminal-background: $terminalBackground;
              --vscode-terminal-foreground: $terminalForeground;
              --vscode-diffEditor-insertedLineBackground: $diffInserted;
              --vscode-diffEditor-removedLineBackground: $diffRemoved;
              --vscode-gitDecoration-addedResourceForeground: $gitAdded;
              --vscode-gitDecoration-modifiedResourceForeground: $gitModified;
              --vscode-gitDecoration-deletedResourceForeground: $gitDeleted;
              --vscode-testing-iconPassed: $testingPassed;
            }
        """.trimIndent()
    }

    fun injectTheme(browser: JBCefBrowser) {
        val css = generateCss().replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", " ")
        val bodyClass = if (isDark()) "vscode-dark" else "vscode-light"
        val js = """
            (function() {
                var style = document.getElementById('rift-theme');
                if (!style) {
                    style = document.createElement('style');
                    style.id = 'rift-theme';
                    document.head.appendChild(style);
                }
                style.textContent = "$css";
                document.body.className = '$bodyClass';
            })();
        """.trimIndent()
        browser.cefBrowser.executeJavaScript(js, browser.cefBrowser.url ?: "http://rift.local/", 0)
    }

    fun registerListeners(parentDisposable: Disposable, onThemeChanged: () -> Unit) {
        val bus = ApplicationManager.getApplication().messageBus.connect(parentDisposable)
        bus.subscribe(LafManagerListener.TOPIC, LafManagerListener {
            onThemeChanged()
        })
        bus.subscribe(EditorColorsManager.TOPIC, EditorColorsListener {
            onThemeChanged()
        })
    }
}
