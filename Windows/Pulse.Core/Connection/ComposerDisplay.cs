using System.Text.Json;

namespace Pulse.Core;

internal static class ComposerDisplay
{
    // Mirror ComposerPage.documentExpression. Revalidate the current document even
    // after discovery, since the target can navigate or replace its iframe.
    const string Document = """
    (()=>{
      if (window.top !== window) return;
      const base = loc => loc.href.split(/[?#]/, 1)[0];
      const main = loc => {
        const hash = loc.hash.slice(1);
        const overlay = value => value.split(/[/#?]/).filter(Boolean)[0] === 'avatar-overlay';
        return !overlay(decodeURIComponent(hash)) && [loc.search, hash].every(q => {
          const params = new URLSearchParams(q);
          return !params.has('detached') && !params.getAll('initialRoute').some(overlay);
        });
      };
      if (!main(location)) return;
      if (base(location) === 'app://-/index.html' && location.origin === 'app://-') return document;
      const flags = new URLSearchParams(location.search).getAll('desktopFrame');
      if (location.origin !== 'codex-frame://prod' || !new RegExp(String.raw`^codex-frame://prod/desktop-frame/public/installed/[a-f0-9]{64}/shell\.html$`).test(base(location)) ||
          flags.length !== 1 || flags[0] !== '1') return;
      const child = document.querySelector('iframe')?.contentDocument;
      if (child?.location?.origin === location.origin &&
          base(child.location) === new URL('index.html', location.href).href &&
          main(child.location)) return child;
    })()
    """;

    static readonly string Renderer = Load();
    static string Load()
    {
        using var reader = new StreamReader(typeof(ComposerDisplay).Assembly.GetManifestResourceStream("Composer.js")!);
        return reader.ReadToEnd();
    }

    static string Checked(string operation) =>
        $"((document)=>{{if(document){{return {operation}}}}})({Document})";

    public static string Probe => Checked("({title:document.title, focused:document.hasFocus(), hidden:document.hidden})");
    public static string Remove => Checked("(()=>{document[Symbol.for('codex-pulse.composer.v2')]?.disposePulse?.();for(const node of document.querySelectorAll('[data-codex-pulse]')){node.disposePulse?.();node.remove()}return true})()");

    public static string Paint(Reading r)
    {
        // Deliberate allow-list. The local session name never leaves the tray.
        string payload = JsonSerializer.Serialize(new {
            speed = r.Speed, turn = r.Turn, cache = r.Cache, grade = r.Grade,
            state = r.State, turnKey = r.TurnKey, language = "zh", totalMode = false, locked = false
        });
        return Checked($"({Renderer}\n)({payload})");
    }
}
