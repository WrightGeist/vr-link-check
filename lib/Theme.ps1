# Bundle the same controls and palette into the existing page and script.
# Live pages keep their same-origin script policy and saved reports stay offline.
function Get-LinkTheme {
    @{
        Css=[IO.File]::ReadAllText("$PSScriptRoot/../ui/theme.css")
        Js=[IO.File]::ReadAllText("$PSScriptRoot/../ui/theme.js")
        Switch='<button type="button" id="theme" role="switch" aria-checked="true">Dark mode</button>'
    }
}

function Get-LinkAssets($Directory) {
    $theme=Get-LinkTheme
    @{
        Page=[IO.File]::ReadAllText("$Directory/index.html").Replace('/* @THEME@ */',$theme.Css).Replace('@SWITCH@',$theme.Switch)
        App=$theme.Js + "`n" + [IO.File]::ReadAllText("$Directory/app.js")
    }
}
