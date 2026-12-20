// litehtml for Needle: a small browser that draws in a Needle panel.
//
// How it works, in order:
//   1. Needle starts this program (run.sh) and they talk in lines of words separated by TABs (the bridge).
//   2. It asks for a panel on the right ("panel page right 480").
//   3. To show a page it fetches it with curl (a separate program, one run per file) and writes every fetch
//      in Needle's journal ("log …"), so you can see each connection it made.
//   4. litehtml (https://github.com/litehtml/litehtml) reads the HTML and CSS and lays the page out.
//      This file is the "container": the part litehtml asks to measure words, find fonts, fetch files, and draw.
//   5. It draws the visible part with canvas_ity (one header, comes with litehtml), saves it as a picture
//      file, and tells Needle "draw page picture 0 0 w h <file>".
//   6. Clicks, the wheel and keys in the panel come back as panel-mouse / panel-wheel / panel-key.
//
// No JavaScript, no cookies, nothing kept between runs except the pictures of the current page (in a folder
// under /tmp that is removed when it stops).

#include <litehtml.h>
#include <litehtml/url.h>
#define CANVAS_ITY_IMPLEMENTATION
#include "canvas_ity.hpp"
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#include "stb_image.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <deque>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

// HOW THIS FILE FITS: built and started by run.sh; a program extension, so it talks to Needle only through the bridge's
// lines (stdin/stdout). Needle shows what it draws as a picture in a panel called "page". litehtml calls this file's
// Browser class back for everything it can't do itself (fonts, measuring words, drawing, fetching pictures).
using namespace litehtml;
using std::string;
using std::vector;

// ------------------------------------------------------------------ talking to Needle (the bridge)
// escape()/decode(): the bridge's word format (\\ \t \n; a stray \r is dropped). send(): one line, flushed at once.
// journal(): a line in Needle's journal. say(): words on Needle's bottom line.
static string escape(const string& s)
{
    string o;
    for(char c : s)
    {
        if(c == '\\') o += "\\\\";
        else if(c == '\t') o += "\\t";
        else if(c == '\n') o += "\\n";
        else if(c != '\r') o += c;
    }
    return o;
}
static vector<string> decode(const string& line)
{
    vector<string> out(1);
    for(size_t i = 0; i < line.size(); i++)
    {
        char c = line[i];
        if(c == '\t') out.emplace_back();
        else if(c == '\\' && i + 1 < line.size())
        {
            char n = line[++i];
            out.back() += n == 't' ? '\t' : n == 'n' ? '\n' : n;
        }
        else out.back() += c;
    }
    return out;
}
static void send(const vector<string>& words)
{
    string line;
    for(size_t i = 0; i < words.size(); i++) line += (i ? "\t" : "") + escape(words[i]);
    line += "\n";
    fwrite(line.data(), 1, line.size(), stdout);
    fflush(stdout);
}
static void journal(const string& what) { send({"log", what}); }
static void say(const string& what) { send({"say", what}); }

// Lines from Needle. Reading is ours (not stdio's), so poll() tells the truth about what's waiting.
static string inbuf;
static bool   input_closed = false;
static std::deque<string> waiting_lines;   // lines read while waiting for a reply, handled later
// read_more(): wait up to timeout_ms (-1 = forever) for Needle to send something, and add it to inbuf. Reading the raw
// input (not C's stdio) means poll() always knows truly whether something is waiting.
// next_line(): first any line saved while waiting for a reply, else the next whole line in inbuf (reading more if needed).
static bool read_more(int timeout_ms)
{
    pollfd p = {0, POLLIN, 0};
    if(poll(&p, 1, timeout_ms) <= 0) return false;
    char buf[65536];
    ssize_t n = read(0, buf, sizeof buf);
    if(n <= 0) { input_closed = true; return false; }
    inbuf.append(buf, n);
    return true;
}
static bool next_line(string& line, int timeout_ms)
{
    if(!waiting_lines.empty()) { line = waiting_lines.front(); waiting_lines.pop_front(); return true; }
    for(;;)
    {
        size_t nl = inbuf.find('\n');
        if(nl != string::npos) { line = inbuf.substr(0, nl); inbuf.erase(0, nl + 1); return true; }
        if(input_closed || !read_more(timeout_ms)) return false;
    }
}
// call <id> <what> <args…> and wait for its reply (other lines wait their turn)
// call(): sends "call <id> ..." and WAITS for "reply <id> ...", saving other lines for later. Returns the reply's words
// ("ok", answers...) or "error ...".  setting(): one of its settings, or the fallback if it's empty.
static int call_id = 0;
static vector<string> call(vector<string> words)
{
    string id = "c" + std::to_string(++call_id);
    words.insert(words.begin(), {"call", id});
    send(words);
    for(;;)
    {
        size_t nl = inbuf.find('\n');
        if(nl == string::npos)
        {
            if(input_closed) return {"error", "Needle went away"};
            read_more(-1);
            continue;
        }
        string line = inbuf.substr(0, nl);
        inbuf.erase(0, nl + 1);
        auto w = decode(line);
        if(w.size() >= 3 && w[0] == "reply" && w[1] == id) return vector<string>(w.begin() + 2, w.end());
        waiting_lines.push_back(line);
    }
}
static string setting(const string& name, const string& fallback)
{
    auto r = call({"setting", "litehtml." + name});
    return r.size() >= 2 && r[0] == "ok" && !r[1].empty() ? r[1] : fallback;
}

// ------------------------------------------------------------------ running a program (curl, fc-match)
// Arguments go straight to the program (no shell), so a web page can't sneak commands in.
// HOW run() WORKS: start a program (curl or fc-match) with a pipe for its output, WITHOUT a shell (so nothing in a web
// address can be treated as a command), read all it prints, wait for it to end, return its exit code.
static int run(const vector<string>& args, string& out)
{
    int fds[2];
    if(pipe(fds) != 0) return -1;
    pid_t pid = fork();
    if(pid < 0) { close(fds[0]); close(fds[1]); return -1; }
    if(pid == 0)
    {
        dup2(fds[1], 1);
        int devnull = open("/dev/null", O_RDONLY);
        if(devnull >= 0) dup2(devnull, 0);
        close(fds[0]);
        close(fds[1]);
        vector<char*> argv;
        for(auto& a : args) argv.push_back(const_cast<char*>(a.c_str()));
        argv.push_back(nullptr);
        execvp(argv[0], argv.data());
        _exit(127);
    }
    close(fds[1]);
    char buf[4096];
    ssize_t n;
    while((n = read(fds[0], buf, sizeof buf)) > 0) out.append(buf, n);
    close(fds[0]);
    int status = 0;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

// read_file(): a whole file into a string. bookmarks(): bookmarks.txt lines "address<TAB>title".
static string read_file(const string& path)
{
    std::ifstream f(path, std::ios::binary);
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

// ------------------------------------------------------------------ bookmarks (in NEEDLE_DATA/bookmarks.txt: address TAB title)
static string bookmarks_file()
{
    const char* d = getenv("NEEDLE_DATA");
    return string(d && *d ? d : ".") + "/bookmarks.txt";
}
static vector<std::pair<string, string>> bookmarks()
{
    vector<std::pair<string, string>> out;
    std::ifstream f(bookmarks_file());
    string line;
    while(std::getline(f, line))
    {
        size_t tab = line.find('\t');
        if(!line.empty()) out.push_back({line.substr(0, tab), tab == string::npos ? "" : line.substr(tab + 1)});
    }
    return out;
}

// ------------------------------------------------------------------ settings (read again for every page)
// cfg: the settings, read from Needle once (read_settings), then updated by "setting" lines.
struct Settings
{
    bool pictures  = true;
    int  timeout   = 20;
    int  text_size = 16;
    int  width     = 480;
    string home;
} cfg;
static bool settings_read = false;
static void read_settings()
{
    if(settings_read) return;
    settings_read = true;
    cfg.pictures  = setting("pictures", "true") == "true";
    cfg.timeout   = std::max(1, atoi(setting("timeout", "20").c_str()));
    cfg.text_size = std::clamp(atoi(setting("text_size", "16").c_str()), 8, 48);
    cfg.width     = std::max(0, atoi(setting("width", "480").c_str()));
    cfg.home      = setting("home", "");
}

// ------------------------------------------------------------------ fetching (every fetch goes in the journal)
// scratch: its own temporary folder for fetched files and pictures. fetches: a counter for unique file names.
// Fetched: the result of one fetch: ok, the bytes, their type, the final address (after redirects), why it failed.
// decode_base64()/percent_decode(): for data: addresses and %xx in addresses.
static string scratch;   // our folder (in NEEDLE_DATA): fetched files and the pictures we send
static int    fetches = 0;

struct Fetched
{
    bool   ok = false;
    string body, type, final_url, why;
};

static string decode_base64(const string& in)
{
    static const string chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    string out;
    int    val = 0, bits = -8;
    for(unsigned char c : in)
    {
        size_t p = chars.find(c);
        if(p == string::npos) continue;
        val = (val << 6) + (int) p;
        bits += 6;
        if(bits >= 0) { out += char((val >> bits) & 0xFF); bits -= 8; }
    }
    return out;
}
static string percent_decode(const string& in)
{
    string out;
    for(size_t i = 0; i < in.size(); i++)
    {
        if(in[i] == '%' && i + 2 < in.size() && isxdigit((unsigned char) in[i + 1]) && isxdigit((unsigned char) in[i + 2]))
        {
            out += (char) strtol(in.substr(i + 1, 2).c_str(), nullptr, 16);
            i += 2;
        }
        else out += in[i];
    }
    return out;
}

// HOW fetch() WORKS: by the address's scheme: data: -> decode it (no connection); file: -> read the file (no connection);
// http/https -> run curl with strict limits (redirects, time, 32 MB, only http/https, no other protocols) into a file,
// and curl's --write-out line tells the status, type, final address, connections, redirects and server address, which
// all go into ONE journal line, so you can see every connection made. A 400+ answer still shows its error page.
static Fetched fetch(const string& address)
{
    Fetched f;
    f.final_url = address;
    string scheme = address.substr(0, address.find(':'));
    for(auto& c : scheme) c = (char) tolower(c);
    if(scheme == "data")
    {   // data:[type][;base64],<data>   (inside the page: no connection)
        size_t comma = address.find(',');
        if(comma == string::npos) { f.why = "a broken data: address"; return f; }
        string head = address.substr(5, comma - 5);
        f.type = head.substr(0, head.find(';'));
        string data = address.substr(comma + 1);
        f.body = head.find(";base64") != string::npos ? decode_base64(percent_decode(data)) : percent_decode(data);
        f.ok = true;
        return f;
    }
    if(scheme == "file")
    {
        string path = address.substr(5);                      // file:/x, file:///x, file://localhost/x
        if(path.rfind("//", 0) == 0) path = path.substr(path.find('/', 2) == string::npos ? path.size() : path.find('/', 2));
        path = percent_decode(path.substr(0, path.find_first_of("?#")));
        struct stat st;
        if(stat(path.c_str(), &st) != 0 || !S_ISREG(st.st_mode)) { f.why = "no file " + path; journal("read " + path + " → not there"); return f; }
        f.body = read_file(path);
        f.ok   = true;
        journal("read " + path + " → " + std::to_string(f.body.size()) + " bytes (a file on this computer, no connection)");
        return f;
    }
    if(scheme != "http" && scheme != "https") { f.why = "litehtml can't open " + scheme + ": addresses"; return f; }

    string file = scratch + "/fetch-" + std::to_string(++fetches);
    string out;
    int code = run({"curl", "--silent", "--show-error", "--location", "--max-redirs", "8",
                    "--max-time", std::to_string(cfg.timeout), "--max-filesize", "33554432", "--compressed",
                    "--proto", "=http,https", "--proto-redir", "=http,https",
                    "--user-agent", "Mozilla/5.0 (Needle litehtml; no JavaScript)",
                    "--output", file,
                    "--write-out", "%{http_code}\t%{content_type}\t%{url_effective}\t%{num_connects}\t%{num_redirects}\t%{remote_ip}",
                    "--", address},
                   out);
    auto w = decode(out);
    while(w.size() < 6) w.emplace_back();
    f.type      = w[1];
    f.final_url = w[2].empty() ? address : w[2];
    string note = "GET " + address + " → ";
    if(code != 0) note += "failed (curl exit " + std::to_string(code) + ")";
    else note += w[0] + (w[1].empty() ? "" : " " + w[1]);
    if(!w[5].empty()) note += " from " + w[5];
    note += ", " + w[3] + " new connection" + (w[3] == "1" ? "" : "s");
    if(w[4] != "0" && !w[4].empty()) note += ", " + w[4] + " redirect" + (w[4] == "1" ? "" : "s") + " → " + f.final_url;
    f.body = read_file(file);
    unlink(file.c_str());
    note += ", " + std::to_string(f.body.size()) + " bytes";
    journal(note);
    int status = atoi(w[0].c_str());
    if(code != 0) { f.why = "couldn't fetch it (curl exit " + std::to_string(code) + ")"; return f; }
    if(status >= 400) { f.why = "the site answered " + w[0]; f.ok = !f.body.empty(); return f; }   // show its error page
    f.ok = true;
    return f;
}

// a web page may not reach files on this computer (only a page that is itself a file may)
// scheme_is(): does the address start with "scheme:" (any capitals)?
// may_load(): a page may load file: things only if it is itself a file (a web page can't read your files).
// file_address(): a path as a file:// address, with % # ? space and control letters written as %xx.
// resolve_url(): a link relative to the page ("../x.png") made into a full address (litehtml's own helper).
static bool scheme_is(const string& a, const char* scheme)
{
    size_t n = strlen(scheme);
    if(a.size() <= n || a[n] != ':') return false;
    for(size_t i = 0; i < n; i++) if(tolower((unsigned char) a[i]) != scheme[i]) return false;
    return true;
}
static bool may_load(const string& page, const string& thing)
{
    return !scheme_is(thing, "file") || scheme_is(page, "file");
}
// a path → a file:// address (characters that mean something in an address are written as %xx)
static string file_address(const string& path)
{
    string out = "file://";
    for(unsigned char c : path)
    {
        if(c == '%' || c == '#' || c == '?' || c == ' ' || c < 0x20)
        {
            char hex[4];
            snprintf(hex, sizeof hex, "%%%02X", c);
            out += hex;
        }
        else out += (char) c;
    }
    return out;
}

static string resolve_url(const string& base, const string& ref)
{
    if(base.empty()) return ref;
    try
    {
        string r = resolve(url(base), url(ref)).str();
        if(r.rfind("file:/", 0) == 0 && r.rfind("file://", 0) != 0) r = "file://" + r.substr(5);   // file:/x → file:///x
        return r;
    }
    catch(...)
    {
        return ref;
    }
}

// ------------------------------------------------------------------ fonts (found with fc-match, TrueType only)
// canvas_ity reads TrueType (.ttf) outlines, so fc-match is asked for TrueType fonts.
// FONTS: canvas_ity draws only TrueType files. FontFile holds one font file's bytes and its measurements, read from the
// font's tables (head: units per em; hhea: ascent, descent, gap; OS/2: x-height). s16/u16 read big-endian numbers safely
// (0 past the end); table() finds a table's position by its 4-letter tag.
struct FontFile
{
    string          path;
    vector<uint8_t> data;
    float           units = 1000, ascent = 800, descent = 200, gap = 0, xheight = 500;
    canvas_ity::canvas measurer{1, 1};   // holds this font, to measure words
};
static std::map<string, std::unique_ptr<FontFile>> font_files;   // by path
static std::map<string, FontFile*> font_by_pattern;

static int s16(const vector<uint8_t>& d, size_t at) { return at + 2 <= d.size() ? (int16_t) (d[at] << 8 | d[at + 1]) : 0; }
static int u16(const vector<uint8_t>& d, size_t at) { return at + 2 <= d.size() ? (uint16_t) (d[at] << 8 | d[at + 1]) : 0; }
static size_t table(const vector<uint8_t>& d, const char* tag)
{
    if(d.size() < 12) return 0;
    int n = u16(d, 4);
    for(int i = 0; i < n && 12 + i * 16 + 16 <= (int) d.size(); i++)
    {
        size_t e = 12 + i * 16;
        if(!memcmp(&d[e], tag, 4)) return (size_t) (d[e + 8] << 24 | d[e + 9] << 16 | d[e + 10] << 8 | d[e + 11]);
    }
    return 0;
}

// load_font_file(): each file is loaded once (a failure is remembered as nullptr too).
static FontFile* load_font_file(const string& path)
{
    auto it = font_files.find(path);
    if(it != font_files.end()) return it->second.get();
    auto ff  = std::make_unique<FontFile>();
    ff->path = path;
    string raw = read_file(path);
    ff->data.assign(raw.begin(), raw.end());
    if(!ff->measurer.set_font(ff->data.data(), (int) ff->data.size(), 16)) { font_files[path] = nullptr; return nullptr; }
    size_t head = table(ff->data, "head"), hhea = table(ff->data, "hhea"), os2 = table(ff->data, "OS/2");
    ff->units   = std::max(16, u16(ff->data, head + 18));
    ff->ascent  = (float) s16(ff->data, hhea + 4);
    ff->descent = (float) -s16(ff->data, hhea + 6);
    ff->gap     = (float) s16(ff->data, hhea + 8);
    ff->xheight = os2 && u16(ff->data, os2) >= 2 ? (float) s16(ff->data, os2 + 86) : ff->units / 2;
    if(ff->xheight <= 0) ff->xheight = ff->units / 2;
    FontFile* p = ff.get();
    font_files[path] = std::move(ff);
    return p;
}

// find_font(): a page's font name is cleaned to letters/digits/space/- (so it can't pass options to fc-match), unknown
// "system" names become sans-serif, then fc-match finds a TrueType file (bold/italic if asked). Answers are remembered.
static FontFile* find_font(string family, int weight, bool italic)
{
    // a web page chooses the name: keep only plain letters, so fc-match gets a name and nothing else
    string clean;
    for(char c : family) if(isalnum((unsigned char) c) || c == ' ' || c == '-') clean += c;
    while(!clean.empty() && clean[0] == ' ') clean.erase(0, 1);
    while(!clean.empty() && clean.back() == ' ') clean.pop_back();
    if(clean.empty() || clean == "system-ui" || clean == "-apple-system" || clean == "BlinkMacSystemFont") clean = "sans-serif";
    string pattern = clean + ":fontformat=TrueType" + (weight >= 600 ? ":bold" : "") + (italic ? ":italic" : "");
    auto   it      = font_by_pattern.find(pattern);
    if(it != font_by_pattern.end()) return it->second;
    string out;
    run({"fc-match", "-f", "%{file}", pattern}, out);
    FontFile* f = out.empty() ? nullptr : load_font_file(out);
    font_by_pattern[pattern] = f;
    return f;
}

struct Font
{
    FontFile* file;
    float     size;
    int       decoration;
};

// ------------------------------------------------------------------ pictures in the page
struct Picture
{
    string          address;
    int             w = 0, h = 0;
    vector<uint8_t> rgba;
    bool            tried = false;
};

// ------------------------------------------------------------------ the browser (litehtml's container)
// BAR: the address line's height at the top of the picture; the page is drawn below it.
static const int BAR = 26;   // the address line at the top of the panel

// THE BROWSER: litehtml calls the "override" methods below (create_font, text_width, draw_..., load_image ...); the
// methods after "what we do" are this program's own: go (open an address), build, layout, show (draw and send), back.
// State: the panel size, the litehtml document, address/base/title/status, scroll position, history, pictures, fonts.
class Browser : public document_container
{
  public:
    int                  W = 0, H = 0;     // the panel's size
    document::ptr        doc;
    string               address, base, title, status;
    float                scroll = 0;
    vector<string>       history;
    vector<Picture>      pictures;
    std::map<string, size_t> picture_ids;
    vector<std::unique_ptr<Font>> fonts;
    std::unique_ptr<canvas_ity::canvas> cv;
    FontFile*            cv_font = nullptr;   // the font file the drawing canvas holds now
    int                  frame   = 0;
    bool                 shown   = false;
    string               following;          // a file of yours this page shows (reloaded when you save it)

    // ---- litehtml asks: fonts and words
    uint_ptr create_font(const font_description& d, const document*, font_metrics* fm) override
    {
        FontFile* ff = nullptr;
        std::stringstream families(d.family);
        string            name;
        while(!ff && std::getline(families, name, ',')) ff = find_font(name, d.weight, d.style != font_style_normal);
        if(!ff) ff = find_font("sans-serif", d.weight, d.style != font_style_normal);
        if(!ff) ff = find_font("DejaVu Sans", 400, false);
        auto f        = std::make_unique<Font>();
        f->file       = ff;
        f->size       = std::max(1.0f, d.size.value());
        f->decoration = d.decoration_line;
        if(fm)
        {
            float s = ff ? f->size / ff->units : 0;
            fm->font_size = f->size;
            fm->ascent    = ff ? std::round(ff->ascent * s) : f->size * 0.8f;
            fm->descent   = ff ? std::round(ff->descent * s) : f->size * 0.2f;
            fm->height    = ff ? std::round((ff->ascent + ff->descent + ff->gap) * s) : f->size * 1.2f;
            fm->x_height  = ff ? ff->xheight * s : f->size * 0.5f;
            fm->ch_width  = measure(f.get(), "0");
            fm->draw_spaces = f->decoration != 0;   // so underlines run under the spaces too
            fm->sub_shift   = f->size * 0.2f;
            fm->super_shift = f->size * 0.35f;
        }
        fonts.push_back(std::move(f));
        return (uint_ptr) fonts.back().get();
    }
    void delete_font(uint_ptr) override {}   // fonts live as long as the page
    float measure(Font* f, const char* text)
    {
        if(!f->file) return (float) strlen(text) * f->size * 0.5f;
        f->file->measurer.set_font(nullptr, 0, f->size);
        return f->file->measurer.measure_text(text);
    }
    pixel_t text_width(const char* text, uint_ptr hFont) override { return measure((Font*) hFont, text); }

    // ---- litehtml asks: drawing
    canvas_ity::canvas& C(uint_ptr hdc) { return *(canvas_ity::canvas*) hdc; }
    static void colour(canvas_ity::canvas& c, canvas_ity::brush_type b, const web_color& w)
    {
        c.set_color(b, w.red / 255.f, w.green / 255.f, w.blue / 255.f, w.alpha / 255.f);
    }
    // clip to every box litehtml says (overflow: hidden and so on); call restore() after
    static void clip_to(canvas_ity::canvas& c, const clipping* clip)
    {
        c.save();
        if(!clip) return;
        clip->apply([&](const clipping& k) {
            const position& p = k.pos();
            float x = k.clips_x() ? (float) p.x : -1e6f, w = k.clips_x() ? (float) p.width : 2e6f;
            float y = k.clips_y() ? (float) p.y : -1e6f, h = k.clips_y() ? (float) p.height : 2e6f;
            c.begin_path();
            c.rectangle(x, y, w, h);
            c.clip();
        });
    }
    void draw_text(uint_ptr hdc, const char* text, uint_ptr hFont, web_color color, const position& pos,
                   const clipping* clip) override
    {
        auto& c = C(hdc);
        Font* f = (Font*) hFont;
        if(!f->file) return;
        if(cv_font != f->file)
        {
            c.set_font(f->file->data.data(), (int) f->file->data.size(), f->size);
            cv_font = f->file;
        }
        else c.set_font(nullptr, 0, f->size);
        clip_to(c, clip);
        colour(c, canvas_ity::fill_style, color);
        float s        = f->size / f->file->units;
        float baseline = (float) pos.y + std::round(f->file->ascent * s);
        c.fill_text(text, (float) pos.x, baseline);
        float thick = std::max(1.0f, std::round(f->size / 14));
        auto  line  = [&](float y) { c.fill_rectangle((float) pos.x, y, (float) pos.width, thick); };
        if(f->decoration & text_decoration_line_underline) line(baseline + thick + 1);
        if(f->decoration & text_decoration_line_line_through) line(baseline - std::round(f->file->xheight * s / 2));
        if(f->decoration & text_decoration_line_overline) line((float) pos.y);
        c.restore();
    }
    pixel_t     pt_to_px(float pt) const override { return pt * 96 / 72; }
    pixel_t     get_default_font_size() const override { return (pixel_t) cfg.text_size; }
    const char* get_default_font_name() const override { return "sans-serif"; }

    void draw_list_marker(uint_ptr hdc, const list_marker& m, const clipping* clip) override
    {
        auto& c = C(hdc);
        if(m.image_id && *m.image_id < pictures.size() && !pictures[*m.image_id].rgba.empty())
        {
            auto& p = pictures[*m.image_id];
            clip_to(c, clip);
            c.draw_image(p.rgba.data(), p.w, p.h, p.w * 4, (float) m.pos.x, (float) m.pos.y, (float) m.pos.width, (float) m.pos.height);
            c.restore();
            return;
        }
        clip_to(c, clip);
        float r = std::min((float) m.pos.width, (float) m.pos.height) / 2, x = (float) m.pos.x + (float) m.pos.width / 2,
              y = (float) m.pos.y + (float) m.pos.height / 2;
        colour(c, canvas_ity::fill_style, m.color);
        colour(c, canvas_ity::stroke_style, m.color);
        if(m.marker_type == list_style_type_square) c.fill_rectangle((float) m.pos.x, (float) m.pos.y, (float) m.pos.width, (float) m.pos.height);
        else if(m.marker_type == list_style_type_disc || m.marker_type == list_style_type_circle)
        {
            c.begin_path();
            c.arc(x, y, m.marker_type == list_style_type_circle ? r - 0.5f : r, 0, 6.2832f);
            if(m.marker_type == list_style_type_circle) c.stroke();
            else c.fill();
        }
        c.restore();
    }

    // pictures: noted now, fetched after the words are on screen (so a page shows at once)
    // load_image(): litehtml found a picture: work out its full address (a web page may not load local files: blocked),
    // give it a number (the same address -> the same number); it is fetched LATER, after the words are shown.
    // get_image_size(): 0x0 until it has been fetched. picture_pattern(): draws a picture, repeated if the CSS says so
    // (at most 4000 tiles), clipped to its box. draw_image(): draws a fetched picture.
    uint_ptr load_image(const std::string& src, const std::string& baseurl, bool) override
    {
        string a  = resolve_url(baseurl.empty() ? base : baseurl, src);
        if(!may_load(address, a)) { journal("not loaded (a web page may not read files on this computer): " + a); a = "about:blocked"; }
        auto   it = picture_ids.find(a);
        if(it != picture_ids.end()) return it->second;
        pictures.push_back({a});
        picture_ids[a] = pictures.size() - 1;
        return pictures.size() - 1;
    }
    void get_image_size(uint_ptr id, size& sz) override
    {
        if(id < pictures.size() && pictures[id].w) sz = {(pixel_t) pictures[id].w, (pixel_t) pictures[id].h};
        else sz = {0, 0};
    }
    void picture_pattern(canvas_ity::canvas& c, const background_layer& bg, const uint8_t* px, int pw, int ph,
                         const clipping* clip)
    {
        clip_to(c, clip);
        c.begin_path();
        c.rectangle((float) bg.clip_box.x, (float) bg.clip_box.y, (float) bg.clip_box.width, (float) bg.clip_box.height);
        c.clip();
        float x = (float) bg.origin_box.x, y = (float) bg.origin_box.y, w = (float) bg.origin_box.width,
              h = (float) bg.origin_box.height;
        if(w < 1 || h < 1) { c.restore(); return; }
        bool  rx = bg.repeat == background_repeat_repeat || bg.repeat == background_repeat_repeat_x;
        bool  ry = bg.repeat == background_repeat_repeat || bg.repeat == background_repeat_repeat_y;
        float left = (float) bg.clip_box.left(), top = (float) bg.clip_box.top();
        if(rx) while(x > left) x -= w;
        if(ry) while(y > top) y -= h;
        float right = rx ? (float) bg.clip_box.right() : x + 1, bottom = ry ? (float) bg.clip_box.bottom() : y + 1;
        int   n     = 0;
        for(float yy = y; yy < bottom && n < 4000; yy += h)
            for(float xx = x; xx < right && n < 4000; xx += w, n++)
                c.draw_image(px, pw, ph, pw * 4, xx, yy, w, h);
        c.restore();
    }
    void draw_image(uint_ptr hdc, const background_layer& layer, uint_ptr id, const clipping* clip) override
    {
        if(id >= pictures.size() || pictures[id].rgba.empty()) return;
        auto& p = pictures[id];
        picture_pattern(C(hdc), layer, p.rgba.data(), p.w, p.h, clip);
    }
    void draw_solid_fill(uint_ptr hdc, const background_layer& layer, const web_color& color, const clipping* clip) override
    {
        auto& c = C(hdc);
        clip_to(c, clip);
        colour(c, canvas_ity::fill_style, color);
        c.begin_path();
        c.rectangle((float) layer.clip_box.x, (float) layer.clip_box.y, (float) layer.clip_box.width, (float) layer.clip_box.height);
        c.clip();
        c.fill_rectangle((float) layer.border_box.x, (float) layer.border_box.y, (float) layer.border_box.width,
                         (float) layer.border_box.height);
        c.restore();
    }
    template <class G> void gradient(uint_ptr hdc, const background_layer& bg, const G& g, const clipping* clip,
                                     const std::function<void(canvas_ity::canvas&, float, float)>& set)
    {
        int w = (int) bg.origin_box.width, h = (int) bg.origin_box.height;
        if(w < 1 || h < 1 || w > 8192 || h > 8192) return;
        canvas_ity::canvas img(w, h);
        set(img, (float) bg.origin_box.x, (float) bg.origin_box.y);
        for(auto& cs : g.color_points)
            img.add_color_stop(canvas_ity::fill_style, cs.offset, cs.color.red / 255.f, cs.color.green / 255.f,
                               cs.color.blue / 255.f, cs.color.alpha / 255.f, cs.hint);
        img.fill_rectangle(0, 0, (float) w, (float) h);
        vector<uint8_t> px((size_t) w * h * 4);
        img.get_image_data(px.data(), w, h, w * 4, 0, 0);
        picture_pattern(C(hdc), bg, px.data(), w, h, clip);
    }
    void draw_linear_gradient(uint_ptr hdc, const background_layer& l, const background_layer::linear_gradient& g,
                              const clipping* clip) override
    {
        gradient(hdc, l, g, clip, [&](canvas_ity::canvas& c, float ox, float oy) {
            c.set_linear_gradient(canvas_ity::fill_style, g.start.x - ox, g.start.y - oy, g.end.x - ox, g.end.y - oy);
        });
    }
    void draw_radial_gradient(uint_ptr hdc, const background_layer& l, const background_layer::radial_gradient& g,
                              const clipping* clip) override
    {
        gradient(hdc, l, g, clip, [&](canvas_ity::canvas& c, float ox, float oy) {
            c.set_css_radial_gradient(canvas_ity::fill_style, g.position.x - ox, g.position.y - oy, g.radius.x, g.radius.y);
        });
    }
    void draw_conic_gradient(uint_ptr hdc, const background_layer& l, const background_layer::conic_gradient& g,
                             const clipping* clip) override
    {
        gradient(hdc, l, g, clip, [&](canvas_ity::canvas& c, float ox, float oy) {
            c.set_conic_gradient(canvas_ity::fill_style, g.position.x - ox, g.position.y - oy, g.angle);
        });
    }
    void draw_borders(uint_ptr hdc, const borders& b, const position& pos, bool, const clipping* clip) override
    {
        auto& c = C(hdc);
        clip_to(c, clip);
        float x = (float) pos.x, y = (float) pos.y, w = (float) pos.width, h = (float) pos.height;
        float l = (float) b.left.width, r = (float) b.right.width, t = (float) b.top.width, bt = (float) b.bottom.width;
        auto side = [&](const border& bd, std::initializer_list<float> pts) {
            if((float) bd.width <= 0 || bd.style == border_style_none || bd.style == border_style_hidden || bd.color.alpha == 0) return;
            colour(c, canvas_ity::fill_style, bd.color);
            c.begin_path();
            auto p = pts.begin();
            c.move_to(p[0], p[1]);
            for(size_t i = 2; i < pts.size(); i += 2) c.line_to(p[i], p[i + 1]);
            c.close_path();
            c.fill();
        };
        side(b.top, {x, y, x + w, y, x + w - r, y + t, x + l, y + t});
        side(b.right, {x + w, y, x + w, y + h, x + w - r, y + h - bt, x + w - r, y + t});
        side(b.bottom, {x + w, y + h, x, y + h, x + l, y + h - bt, x + w - r, y + h - bt});
        side(b.left, {x, y + h, x, y, x + l, y + t, x + l, y + h - bt});
        c.restore();
    }
    void draw_combobox_marker(uint_ptr hdc, const position& p, const web_color& color, const clipping* clip) override
    {
        auto& c = C(hdc);
        clip_to(c, clip);
        colour(c, canvas_ity::fill_style, color);
        c.begin_path();
        c.move_to((float) p.x, (float) p.y);
        c.line_to((float) p.x + (float) p.width, (float) p.y);
        c.line_to((float) p.x + (float) p.width / 2, (float) p.y + (float) p.height);
        c.close_path();
        c.fill();
        c.restore();
    }
    void draw_checkbox_marker(uint_ptr hdc, const position& p, const web_color& color, const clipping* clip) override
    {
        auto& c = C(hdc);
        clip_to(c, clip);
        colour(c, canvas_ity::stroke_style, color);
        c.set_line_width(std::max(1.0f, (float) p.width / 7));
        c.begin_path();
        c.move_to((float) p.x + (float) p.width * 0.2f, (float) p.y + (float) p.height * 0.55f);
        c.line_to((float) p.x + (float) p.width * 0.42f, (float) p.y + (float) p.height * 0.8f);
        c.line_to((float) p.x + (float) p.width * 0.82f, (float) p.y + (float) p.height * 0.2f);
        c.stroke();
        c.restore();
    }

    // ---- litehtml tells / asks: the rest
    void set_caption(const char* caption) override { title = caption ? caption : ""; }
    void set_base_url(const char* b) override { if(b && *b) base = resolve_url(address, b); }
    void link(const std::shared_ptr<document>&, const element::ptr&) override {}
    void on_anchor_click(const char* href, const element::ptr&) override
    {
        if(!href || !*href) return;
        string target = resolve_url(base, href);
        if(!may_load(address, target)) { say("litehtml: a web page can't open files on this computer (" + target + ")"); return; }
        string here = address.substr(0, address.find('#')), there = target.substr(0, target.find('#'));
        size_t hash = target.find('#');
        if(there == here && hash != string::npos) { jump_to(target.substr(hash + 1)); return; }
        pending_link = target;   // opened after litehtml finishes the click
    }
    string pending_link;
    void   on_mouse_event(const element::ptr&, mouse_event) override {}
    void   set_cursor(const char*) override {}
    void   transform_text(std::string& text, text_transform tt) override
    {
        if(tt == text_transform_uppercase) for(auto& c : text) c = (char) toupper((unsigned char) c);
        else if(tt == text_transform_lowercase) for(auto& c : text) c = (char) tolower((unsigned char) c);
        else if(tt == text_transform_capitalize && !text.empty()) text[0] = (char) toupper((unsigned char) text[0]);
    }
    std::map<string, Fetched> styles;   // this page's stylesheets
    void import_css(std::string& text, const std::string& href, std::string& baseurl) override
    {
        string a = resolve_url(baseurl.empty() ? base : baseurl, href);
        if(!may_load(address, a)) { journal("not loaded (a web page may not read files on this computer): " + a); text.clear(); return; }
        auto   kept = styles.find(a);                    // fetched already for this page (it's being made again)
        Fetched f = kept != styles.end() ? kept->second : (styles[a] = fetch(a));
        text      = f.ok ? f.body : "";
        baseurl   = f.final_url;
    }
    void get_viewport(position& vp) const override { vp = {0, 0, (pixel_t) W, (pixel_t) std::max(0, H - BAR)}; }
    element::ptr create_element(const char*, const string_map&, const std::shared_ptr<document>&) override { return nullptr; }
    void get_media_features(media_features& m) const override
    {
        m.type        = media_type_screen;
        m.width       = W;
        m.height      = std::max(0, H - BAR);
        m.color       = 8;
        m.monochrome  = 0;
        m.color_index = 0;
        m.resolution  = 96;
        m.hover       = media_hover_hover;
        m.any_hover   = media_hover_hover;
        m.pointer     = media_pointer_fine;
        m.any_pointer = media_pointer_fine;
    }
    void get_language(std::string& language, std::string& culture) const override { language = "en"; culture = ""; }

    // ---- what we do
    // layout(): let litehtml place everything for the panel's width. clamp_scroll(): never scroll past the top or the end.
    // jump_to(): scroll to the element with that id (from "#part" in an address; the id is cleaned first).
    void layout()
    {
        if(!doc || W <= 0) return;
        doc->render((pixel_t) W);
        clamp_scroll();
    }
    float page_height() const { return doc ? (float) doc->height() : 0; }
    void  clamp_scroll()
    {
        float most = std::max(0.0f, page_height() - (float) (H - BAR));
        scroll     = std::clamp(scroll, 0.0f, most);
    }
    void jump_to(const string& id)
    {
        if(!doc || id.empty()) return;
        string safe;
        for(char c : id) if(isalnum((unsigned char) c) || c == '-' || c == '_') safe += c;
        element::ptr el;
        try { el = doc->root()->select_one("#" + safe); } catch(...) {}
        if(!el) return;
        scroll = (float) el->get_placement().y;
        clamp_scroll();
        show();
    }

    // draw what's visible into a picture file and tell Needle to show it
    // HOW show() WORKS: a white canvas the panel's size -> litehtml draws the visible part of the page below the address
    // line, shifted by the scroll -> the address line (or the status while fetching) -> a thin scroll bar when the page is
    // longer than the panel -> the picture is saved as a PPM file (R G B) and Needle is told to draw it -> the file from
    // two pictures ago is deleted.
    void show()
    {
        if(W <= 0 || H <= 0) return;
        if(!cv || cv->width() != W || cv->height() != H) cv = std::make_unique<canvas_ity::canvas>(W, H);
        auto& c = *cv;
        cv_font = nullptr;
        c.global_composite_operation = canvas_ity::source_copy;
        c.set_color(canvas_ity::fill_style, 1, 1, 1, 1);
        c.fill_rectangle(0, 0, (float) W, (float) H);
        c.global_composite_operation = canvas_ity::source_over;
        if(doc)
        {
            c.save();
            c.begin_path();
            c.rectangle(0, BAR, (float) W, (float) (H - BAR));
            c.clip();
            position view(0, (pixel_t) BAR, (pixel_t) W, (pixel_t) (H - BAR));   // in the picture's pixels
            doc->draw((uint_ptr) &c, 0, (pixel_t) (BAR - std::round(scroll)), &view);
            c.restore();
        }
        // the address line
        c.set_color(canvas_ity::fill_style, 0.93f, 0.93f, 0.93f, 1);
        c.fill_rectangle(0, 0, (float) W, BAR);
        c.set_color(canvas_ity::fill_style, 0.75f, 0.75f, 0.75f, 1);
        c.fill_rectangle(0, BAR - 1, (float) W, 1);
        FontFile* ui = find_font("sans-serif", 400, false);
        if(ui)
        {
            c.set_font(ui->data.data(), (int) ui->data.size(), 13);
            cv_font = ui;
            c.set_color(canvas_ity::fill_style, 0.2f, 0.2f, 0.2f, 1);
            string line = status.empty() ? (address.empty() ? "litehtml — Ctrl+Alt+U (or Ctrl+L here) opens an address" : address) : status;
            c.fill_text(line.c_str(), 8, 17, (float) W - 16);
        }
        if(doc && page_height() > H - BAR)
        {   // where you are on the page
            float view = (float) (H - BAR), total = page_height();
            float bar_h = std::max(20.0f, view * view / total), bar_y = BAR + (view - bar_h) * scroll / (total - view);
            c.set_color(canvas_ity::fill_style, 0, 0, 0, 0.25f);
            c.fill_rectangle((float) W - 5, bar_y, 4, bar_h);
        }
        vector<uint8_t> rgba((size_t) W * H * 4);
        c.get_image_data(rgba.data(), W, H, W * 4, 0, 0);
        string path = scratch + "/frame-" + std::to_string(++frame) + ".ppm";
        FILE*  f    = fopen(path.c_str(), "wb");
        if(!f) return;
        fprintf(f, "P6\n%d %d\n255\n", W, H);
        vector<uint8_t> rgb((size_t) W * H * 3);
        for(size_t i = 0, n = (size_t) W * H; i < n; i++) memcpy(&rgb[i * 3], &rgba[i * 4], 3);
        fwrite(rgb.data(), 1, rgb.size(), f);
        fclose(f);
        send({"draw", "page", "picture 0 0 " + std::to_string(W) + " " + std::to_string(H) + " " + path});
        if(frame > 2) unlink((scratch + "/frame-" + std::to_string(frame - 2) + ".ppm").c_str());
    }

    // open_panel(): ask for the panel once, and say which keys it wants while it has the keyboard.
    void open_panel()
    {
        if(!shown) { send({"panel", "page", "right", std::to_string(cfg.width)}); shown = true; }
        send({"panel-keys", "page", "up", "down", "pageup", "pagedown", "home", "end", "space", "shift+space",
              "alt+left", "backspace", "f5", "ctrl+l", "ctrl+d", "alt+home", "escape"});
    }

    // HOW go() WORKS: trim the address; with no known scheme, "/x" becomes a file and "example.com" becomes https://;
    // show "fetching ..."; fetch; failure -> say why. Not HTML/text/XML -> refuse. Otherwise remember the old address in the
    // history (at most 100), reset everything for the new page, build it, jump to its #part, show it, and then start
    // fetching its pictures in the background.
    void go(const string& where, bool remember = true)
    {
        read_settings();
        open_panel();
        string a = where;
        while(!a.empty() && isspace((unsigned char) a.back())) a.pop_back();
        while(!a.empty() && isspace((unsigned char) a[0])) a.erase(0, 1);
        if(a.empty()) return;
        string scheme = a.substr(0, a.find(':'));
        for(auto& ch : scheme) ch = (char) tolower(ch);
        if(a.find(':') == string::npos || (scheme != "http" && scheme != "https" && scheme != "file" && scheme != "data"))
            a = a[0] == '/' ? file_address(a) : "https://" + a;   // "example.com" → https://example.com, "/x" → a file
        status = "fetching " + a + " …";
        show();
        Fetched f = fetch(a);
        status.clear();
        if(!f.ok)
        {
            say("litehtml: " + f.why);
            if(!doc) { status = f.why; show(); }
            return;
        }
        if(!f.type.empty() && f.type.find("html") == string::npos && f.type.find("text/plain") == string::npos &&
           f.type.find("xml") == string::npos)
        {
            say("litehtml: that's " + f.type + ", not a page");
            return;
        }
        if(remember && !address.empty() && address != f.final_url) history.push_back(address);
        if(history.size() > 100) history.erase(history.begin());
        address = base = f.final_url;
        title.clear();
        scroll = 0;
        pictures.clear();
        picture_ids.clear();
        styles.clear();
        last_html = f.body;
        last_type = f.type;
        build();
        size_t hash = address.find('#');
        if(hash != string::npos) jump_to(address.substr(hash + 1));
        show();
        say(title.empty() ? address : title);
        if(cfg.pictures) want_pictures = true;
    }

    // make the page from its HTML (again, when the text size changes)
    string last_html, last_type;
    // build(): plain text is wrapped in <pre> (with < and & escaped) so it shows as written; then litehtml reads the HTML
    // (an error just means "couldn't read that page") and lays it out.
    void   build()
    {
        string html = last_html;
        if(last_type.find("text/plain") != string::npos)
        {   // a plain text file: show it as it is
            string esc;
            for(char ch : html) esc += ch == '<' ? string("&lt;") : ch == '&' ? string("&amp;") : string(1, ch);
            html = "<pre style='white-space:pre-wrap'>" + esc + "</pre>";
        }
        doc.reset();
        fonts.clear();
        try
        {
            doc = document::createFromString(html, this);
        }
        catch(...)
        {
            doc.reset();
        }
        if(!doc) { say("litehtml couldn't read that page"); return; }
        layout();
    }

    // fetch the page's pictures one at a time between other things (so you can scroll meanwhile)
    bool want_pictures = false;
    // fetch_one_picture(): fetch the first picture not tried yet and decode it (PNG/JPEG/GIF/BMP via stb_image; too big or
    // unknown formats are noted in the journal). Returns false when there are none left. One per loop, so keys still work.
    // back(): the previous address from the history, without adding to it.
    bool fetch_one_picture()
    {
        for(auto& p : pictures)
        {
            if(p.tried) continue;
            p.tried   = true;
            Fetched f = fetch(p.address);
            if(f.ok)
            {
                int   n = 0;
                auto* px = stbi_load_from_memory((const stbi_uc*) f.body.data(), (int) f.body.size(), &p.w, &p.h, &n, 4);
                if(px && p.w > 0 && p.h > 0 && (size_t) p.w * p.h < 40000000)
                    p.rgba.assign(px, px + (size_t) p.w * p.h * 4);
                else
                {
                    p.w = p.h = 0;
                    journal("picture not shown (litehtml reads PNG, JPEG, GIF, BMP; not SVG or WebP): " + p.address);
                }
                if(px) stbi_image_free(px);
            }
            return true;
        }
        return false;
    }

    void back()
    {
        if(history.empty()) { say("litehtml: nothing to go back to"); return; }
        string a = history.back();
        history.pop_back();
        go(a, false);
    }
};

static Browser b;

// ------------------------------------------------------------------ what Needle says
// scroll_by(): scroll, keep it in range, draw again.
static void scroll_by(float dy)
{
    b.scroll += dy;
    b.clamp_scroll();
    b.show();
}

// HOW handle() WORKS (one line from Needle): run litehtml:x -> its command (open asks for an address offering your
// bookmarks; show-this-page follows the file you're editing; bookmark appends to bookmarks.txt; close closes the panel);
// event doc.save of the followed file -> show it again, keeping the scroll place; setting -> use it now (a new text
// size rebuilds the page and keeps your place proportionally); panel-size -> re-layout if the width changed;
// panel-wheel / panel-key -> scrolling and the panel's keys; panel-mouse -> a click on the address line asks for an
// address, elsewhere litehtml handles it (a clicked link is opened, else redraw if something changed).
static void handle(const vector<string>& w)
{
    const string& what = w[0];
    auto arg = [&](size_t i) { return i < w.size() ? w[i] : string(); };
    if(what == "run")
    {
        string cmd = arg(1);
        if(cmd == "litehtml:open")
        {
            if(!arg(2).empty()) return b.go(arg(2));
            read_settings();
            vector<string> ask = {"ask", "Address (Ctrl+D bookmarks a page; Tab takes the first): ", b.address.empty() ? cfg.home : b.address};
            for(auto& bm : bookmarks()) ask.push_back(bm.first);
            auto r = call(ask);
            if(r.size() >= 2 && r[0] == "ok" && !r[1].empty()) b.go(r[1]);
        }
        else if(cmd == "litehtml:show-this-page")
        {
            auto r = call({"path"});
            string path = r.size() >= 2 && r[0] == "ok" ? r[1] : "";
            if(path.empty()) { say("litehtml: save the page to a file first"); return; }
            b.following = path;
            b.go(file_address(path));
        }
        else if(cmd == "litehtml:back") b.back();
        else if(cmd == "litehtml:home")
        {
            read_settings();
            if(cfg.home.empty()) say("litehtml: no home page yet (setting litehtml.home)");
            else b.go(cfg.home);
        }
        else if(cmd == "litehtml:bookmark")
        {
            if(b.address.empty()) { say("litehtml: no page to bookmark"); return; }
            for(auto& bm : bookmarks())
                if(bm.first == b.address) { say("litehtml: it's already bookmarked"); return; }
            std::ofstream f(bookmarks_file(), std::ios::app);
            string t = b.title;
            for(auto& ch : t) if(ch == '\n' || ch == '\r' || ch == '\t') ch = ' ';   // one bookmark, one line
            f << b.address << "\t" << t << "\n";
            say(f ? "litehtml: bookmarked " + (b.title.empty() ? b.address : b.title) : "litehtml: couldn't write " + bookmarks_file());
        }
        else if(cmd == "litehtml:reload") { if(!b.address.empty()) b.go(b.address, false); }
        else if(cmd == "litehtml:close")
        {
            if(b.shown) send({"panel-close", "page"});
            b.shown = false;
            b.following.clear();
        }
    }
    else if(what == "event" && arg(1) == "doc.save")
    {   // you saved the page this shows: show it again
        if(!b.following.empty() && b.shown && arg(2) == b.following)
        {
            float keep = b.scroll;
            b.go(file_address(b.following), false);
            b.scroll = keep;
            b.clamp_scroll();
            b.show();
        }
    }
    else if(what == "setting")
    {   // you changed one of its settings: use it now
        string name = arg(1), value = arg(2);
        if(name == "pictures")
        {
            cfg.pictures = value == "true";
            if(cfg.pictures && b.doc) b.want_pictures = true;
        }
        else if(name == "home") cfg.home = value;
        else if(name == "timeout") cfg.timeout = std::max(1, atoi(value.c_str()));
        else if(name == "width")
        {
            cfg.width = std::max(0, atoi(value.c_str()));
            if(b.shown) send({"panel", "page", "right", std::to_string(cfg.width)});
        }
        else if(name == "text_size")
        {
            cfg.text_size = std::clamp(atoi(value.c_str()), 8, 48);
            if(b.doc)
            {
                float at = b.page_height() > 0 ? b.scroll / b.page_height() : 0;   // keep your place
                b.build();
                b.scroll = at * b.page_height();
                b.clamp_scroll();
                b.show();
            }
        }
    }
    else if(what == "panel-size")
    {
        int nw = atoi(arg(2).c_str()), nh = atoi(arg(3).c_str());
        if(nw == b.W && nh == b.H) return;
        bool wider = nw != b.W;
        b.W = nw;
        b.H = nh;
        if(wider) b.layout();
        else b.clamp_scroll();
        b.show();
    }
    else if(what == "panel-wheel") scroll_by(-(float) atof(arg(3).c_str()) * 48);
    else if(what == "panel-key")
    {
        string k = arg(2);
        float  page = (float) std::max(40, b.H - BAR - 40);
        if(k == "down") scroll_by(40);
        else if(k == "up") scroll_by(-40);
        else if(k == "pagedown" || k == "space") scroll_by(page);
        else if(k == "pageup" || k == "shift+space") scroll_by(-page);
        else if(k == "home") scroll_by(-1e9f);
        else if(k == "end") scroll_by(1e9f);
        else if(k == "alt+left" || k == "backspace") b.back();
        else if(k == "f5") { if(!b.address.empty()) b.go(b.address, false); }
        else if(k == "ctrl+l") handle({"run", "litehtml:open"});
        else if(k == "ctrl+d") handle({"run", "litehtml:bookmark"});
        else if(k == "alt+home") handle({"run", "litehtml:home"});
        else if(k == "escape") handle({"run", "litehtml:close"});
    }
    else if(what == "panel-mouse" && b.doc)
    {
        string kind = arg(2);
        float  x = (float) atof(arg(3).c_str()), y = (float) atof(arg(4).c_str());
        if(y < BAR) { if(kind == "down") handle({"run", "litehtml:open"}); return; }
        float  py = y - BAR + b.scroll;
        bool   again = false;
        auto   note = [&](const position&) { again = true; };
        if(kind == "move") b.doc->on_mouse_over(x, py, x, y - BAR, note);
        else if(kind == "down") b.doc->on_lbutton_down(x, py, x, y - BAR, note);
        else if(kind == "up") b.doc->on_lbutton_up(x, py, x, y - BAR, note);
        if(!b.pending_link.empty())
        {
            string l = b.pending_link;
            b.pending_link.clear();
            b.go(l);
        }
        else if(again) b.show();
    }
}

// remove_scratch(): deletes its temporary folder (at exit and on a stop signal), so nothing of the page is kept.
static void remove_scratch()
{
    if(scratch.empty()) return;
    DIR* d = opendir(scratch.c_str());
    if(d)
    {
        while(dirent* e = readdir(d))
            if(strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) unlink((scratch + "/" + e->d_name).c_str());
        closedir(d);
    }
    rmdir(scratch.c_str());
}
static void on_signal(int) { remove_scratch(); _exit(0); }

// HOW main() WORKS: make a private temporary folder (in its data folder, so Needle can read the pictures even inside
// the wall) -> clean up on exit or signals -> tell Needle its commands and key, and that it wants doc.save events ->
// THE LOOP: if pictures are waiting, don't wait for Needle (timeout 0); when nothing came, fetch one picture, and after
// the last, lay out and redraw (now with pictures). A line from Needle is handled; "bye" or Needle closing ends it.
int main()
{
    signal(SIGPIPE, SIG_IGN);
    // pictures go in its own data folder: Needle reads them from there (and so it works inside a wall too)
    const char* tmp = getenv("NEEDLE_DATA");
    if(!tmp || !*tmp) tmp = getenv("XDG_RUNTIME_DIR");
    string      dir = string(tmp && *tmp ? tmp : "/tmp") + "/frames-XXXXXX";
    vector<char> name(dir.begin(), dir.end());
    name.push_back(0);
    if(!mkdtemp(name.data())) { fprintf(stderr, "couldn't make a folder in %s\n", dir.c_str()); return 1; }
    scratch = name.data();
    atexit(remove_scratch);
    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);
    signal(SIGHUP, on_signal);

    send({"command", "litehtml:open", "Opens a web address in the litehtml panel (\"example.com\", or a file's path)."});
    send({"command", "litehtml:show-this-page", "Shows the page you're editing in the litehtml panel; saving shows it again."});
    send({"command", "litehtml:back", "Goes back to the page before, in the litehtml panel."});
    send({"command", "litehtml:reload", "Fetches the litehtml page again."});
    send({"command", "litehtml:close", "Closes the litehtml panel."});
    send({"command", "litehtml:home", "Opens your home page (setting litehtml.home)."});
    send({"command", "litehtml:bookmark", "Bookmarks the page shown (Ctrl+D in the panel); Ctrl+Alt+U offers them."});
    send({"key", "ctrl+alt+b", "litehtml:show-this-page"});
    // its settings are in extension.txt; it reads them once, then hears "setting <name> <value>" when one changes
    send({"on", "doc.save"});

    string line;
    for(;;)
    {
        bool busy = b.want_pictures;
        if(!next_line(line, busy ? 0 : -1))
        {
            if(input_closed) break;
            if(b.want_pictures)
            {   // nothing from Needle just now: fetch the next picture
                if(b.fetch_one_picture())
                {
                    bool more = false;
                    for(auto& p : b.pictures) if(!p.tried) more = true;
                    if(!more)
                    {
                        b.want_pictures = false;
                        b.layout();
                        b.show();
                    }
                }
                else b.want_pictures = false;
            }
            continue;
        }
        auto w = decode(line);
        if(w.empty()) continue;
        if(w[0] == "bye") break;
        if(w[0] == "hello") fprintf(stderr, "litehtml %s started (litehtml %s)\n", "1", "8cf3cbb");
        else handle(w);
        fflush(stderr);
    }
    return 0;
}
