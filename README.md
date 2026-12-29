## Name

Web::VWF - Versatile Web Framework - easily build a website to support different languages and client platforms

## Version

Version 0.007.0

## Synopsis

A site's page script, `cgi-bin/page.fcgi`, is all of this:

```perl
    use FindBin;
    use Web::VWF;

    Web::VWF->new({ directory => "$FindBin::Bin/../conf" })->run();
```

## Description

Web::VWF is [VWF](https://github.com/nigelhorne/vwf), the Versatile Web
Framework, packaged as a CPAN distribution.  It is an MVC framework for
building responsive websites that adapt to the client's language, to the kind
of client (web, mobile, robot, search engine or AI crawler) and to whichever
database back end the site uses.

This module is the distribution's front door: it holds the version number, this
overview, and the one thing a site builds by hand - ["new"](#new), the site's
configuration and the directory the server keeps it in.  The work of the
framework is done by these modules:

- [Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay)

    The page renderer.  Given the configuration, the browser's language and the
    kind of client it is, it finds the right template for a page and renders it.
    A site subclasses it for each of its pages.

- [Web::VWF::Config](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AConfig)

    Reads the site's XML configuration.

- [Web::VWF::Allow](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AAllow)

    Access control and rate limiting.

- [Web::VWF::Blacklist](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ABlacklist)

    The country blacklist, shared by the page script, [Web::VWF::Allow](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AAllow) and
    [Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay).

- [Web::VWF::Utils](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AUtils)

    Cache initialisation and the Haversine distance calculation.

- [Web::VWF::CAPTCHA](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ACAPTCHA)

    reCAPTCHA integration and the bypass that follows a solved challenge.

- [Web::VWF::Mail](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AMail)

    Sends mail through sendmail(1), signed with DKIM when the site has a key.

- [Web::VWF::Throttle](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AThrottle)

    A YAML backend for Data::Throttler that also works on Windows.

- [Web::VWF::Data::&lt;source>](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AData%3A%3A%3Csource%3E)

    The data access layer: CSV, XML and SQLite, through Database::Abstraction.

`example/` in this distribution is a small working site to copy and adapt:
`example/cgi-bin/page.fcgi` is the page script, `example/conf/default` is the
configuration (placeholders only - put real keys in your own copy), and
`example/templates/` holds the templates.  Run it from the command line with
`CONFIG_DIR=$(pwd)/example/conf root_dir=$(pwd)/example perl -Ilib example/cgi-bin/page.fcgi page=index`.

A site's templates sit under a path built from the page's class name,
so the file to change when the page module is `Web::VWF::Display::index` is
`templates/web/Web/VWF/Display/index.tmpl` - see [Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay)
for the rest of the search order.

A site that used to carry a renamed copy of VWF of its own deletes that copy,
installs this distribution, renames `VWF::` to `Web::VWF::` in its own code,
and moves its templates from `.../VWF/Display/` to `.../Web/VWF/Display/`.

## Setting Up a New Website

First install this distribution on the web server.  The framework and its pages
(`index`, `meta_data` and `captcha`) are then found in `@INC`, so a new site
needs only a page script, a configuration file and templates.  From the
distribution's directory, with `SITE` set to the new site's directory:

```
    mkdir -p $SITE/cgi-bin $SITE/conf $SITE/databases $SITE/templates/web/Web/VWF/Display
    cp example/cgi-bin/page.fcgi $SITE/cgi-bin/
    cp example/databases/index.csv $SITE/databases/
    cp example/templates/web/Web/VWF/Display/index.tmpl \
            example/templates/web/Web/VWF/Display/meta_data.tmpl \
            example/templates/web/Web/VWF/Display/captcha.tmpl \
            $SITE/templates/web/Web/VWF/Display/
    chmod +x $SITE/cgi-bin/page.fcgi
```

Then write `$SITE/conf/default`.  This is enough to start with:

```
    <?xml version="1.0"?>
    <config>
            <root_dir>/path/to/the/site</root_dir>
            <vwflog>/var/log/example.com/vwf.log</vwflog>
            <display>
                    <page>
                            <name>index</name>
                            <description>The home page</description>
                    </page>
            </display>
            <SiteTitle>
                    <Default>My Site</Default>
            </SiteTitle>
            <security>
                    <csrf>
                            <secret>the output of: openssl rand -hex 32</secret>
                    </csrf>
            </security>
    </config>
```

The web server must be able to write the `vwflog` file.  To show a CAPTCHA to
a client that makes too many requests, add ["`recaptcha`"](#recaptcha).  `example/conf/default`
shows more settings, but do not use it unchanged: it names the example's own
`states` and `planets` pages and their data, and its keys and secrets are placeholders.

Test the site from the command line before pointing the web server at it:

```
    CONFIG_DIR=$SITE/conf root_dir=$SITE perl $SITE/cgi-bin/page.fcgi page=index
```

`CONFIG_DIR` stops configuration found elsewhere on the machine, such as in
`~/lib/conf`, being mixed in.

Some things to bear in mind:

- If the configuration has a `<display><directory>`, page modules are loaded
from there and _not_ from `@INC`, so copy them into it:

    ```
        cp lib/Web/VWF/Display/index.pm lib/Web/VWF/Display/meta_data.pm /that/directory/
    ```

    `captcha.pm` is always taken from the installed distribution.  A copied module
    must be copied again after an upgrade.

- A module and its template go together.  After copying a newer `meta_data.pm`,
copy `meta_data.tmpl` too, or the charts will be missing.
- Templates may be under `templates/default/web/` instead of `templates/web/`.
Copy to whichever the site already uses.
- The contact form on the home page needs `databases/index.csv`, which lists
who it can send to.  Replace the example's entries with your own.  The rest of
the site works without it.  The form also needs `security.csrf.secret`, as
above; delete the form from `index.tmpl` if the site has nobody to contact.
- The configuration above leaves out the `meta_data` dashboard, because it shows
details of the server and its traffic to anyone who asks for it.  If you want it
to be public, add it inside `<display>`:

    ```
        <page>
                <name>meta_data</name>
                <description>Charts of the server and its traffic</description>
        </page>
    ```

    and test it with `page=meta_data`.

## Configuration

A site is configured by files, usually XML, in its `conf/` directory (see
[Web::VWF::Config](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AConfig) for where they are looked for, in which order, and how an
environment variable of the same name as a top-level key overrides that key).
The file named `default` is read first, then one named for the site's domain
name, then `$CONFIG_FILE`.  `example/conf/default` is a complete working
example.

Every setting is optional.  What a site does not say gets the default given
below, which is what the framework did before the setting existed.

### Environment Variables

- `CONFIG_DIR`

    The one directory configuration is read from.  When it is set nothing else is
    searched.  It must exist.

- `CONFIG_FILE`

    An extra configuration file, read after `default` and the domain's file.

- `root_dir`

    The site's own directory: where the templates are.  It also overrides the `root_dir` of every cache driver,
    and the one in the configuration.  The server's directory of sites, for a
    server that has one directory for each, is the `directory` argument of
    ["new"](#new) and defaults to this variable and then to `/usr/lib/vwf`.

- `CACHEDIR`, `CACHE_DIR`

    Where the file-based caches (`File` and `BerkeleyDB`) are kept, so that they
    need not be inside the site: `CACHEDIR` is used if it is set and not empty,
    else `CACHE_DIR`.  Either beats `root_dir` above, and the directory is
    created if it does not exist.

### Pages: `Display`

```
    <display>
            <directory>/path/to/modules</directory>
            <page>
                    <name>states</name>
                    <description>Displays information about the U.S. states</description>
                    <directory>/path/to/this/page</directory>
            </page>
    </display>
```

One `page` for each page that `?page=` may name.  The `name` is required and
may only be word characters.  The `description` is shown in the `300 Multiple
Choices` response, which lists the pages when no `page` is given.  A page is
the class `Web::VWF::Display::<name>` and its template.

`directory` says where the page modules are.  In `display` it is the default
for all of them, in a `page` it is that page's alone and wins.  It is where the
`<name>.pm` file is, not a directory of templates.  A relative one is
taken from the directory the page script is in.  A page with no directory at
all is found in `@INC`.

With no `page` at all, `display`'s `directory` is searched and every `.pm`
in it, except `captcha.pm`, is a page.  With no `display` either, that is
`../lib/Web/VWF/Display` beside the script.

The old `pages` is read when there is no `display`, as is its old form of one
string of names, `<pages>index, meta_data</pages>`.

### Data: `Databases` and `Data`

```
    <databases>
            <directory>/path/to/files</directory>
    </databases>
    <data>
            <directory>/path/to/drivers</directory>
            <driver>
                    <name>states</name>
                    <description>List of data about the U.S. states</description>
                    <directory>/path/to/this/driver</directory>
            </driver>
    </data>
```

`databases` says where the data files are (CSV, XML, SQLite), and `data` where the
drivers that read them are: the [Database::Abstraction](https://metacpan.org/pod/Database%3A%3AAbstraction) subclasses.  They are
separate so that the files may be kept apart from code.

`databases`'s `directory` is the directory of the data files.  Default:
`../databases` beside the script.  Pages are told it as `database_dir` and
`databasedir`.  The old top-level `database_dir` is read when there is no
`directory` in `databases`.

One `driver` in `data` for each driver a page may use.  A page is given each as
a variable named for the last part of its class, lower-cased: the module
`Web::VWF::Data::states` is `$states` in the page.  A `name` with no `::` in it is
a `Web::VWF::Data::` module; one with `::`, such as `Bands::Data::bands`, is
used as written.  The `description` is only logged.

`directory` is where the driver's `.pm` file is, named for the last part of the
class: in the `driver` for that driver alone, in `data` for all of them.  With
neither, the drivers are looked for in the `databases` directory.  A driver that
is not in the `data` or `databases` directory is taken from `@INC`, which is
how a site uses the distribution's own `Web::VWF::Data::index`.  Only the
`directory` of a `driver` is strict: a driver that is not in it is not loaded.

What is loaded, in order of preference:

- 1. the `driver` elements;
- 2. the old `data_modules`, one string of names, `index, states` (an empty
one means none);
- 3. every `.pm` in the `data` directory, or failing that the `databases`
directory;
- 4. the default, `Web::VWF::Data::index`.

A module that cannot be loaded is logged and skipped; the pages that do not
need it still work.

Take care in naming a driver's own configuration: the drivers are given the
configuration's top-level keys as their constructor arguments, so a key called
`data` would replace the rows of every database.  The framework discards those
rows, but a driver of your own that is constructed elsewhere must do the same.

### Other Settings

- `supported_languages`

    The languages the site has templates for.  Default: `en-gb`.

- `allow_ips`

    Addresses always allowed through the access control.  Default: `127.0.0.1`;
    a site should add its own.  It is not called `allowed_ips`,
    which would be taken as a constructor argument by [CGI::ACL](https://metacpan.org/pod/CGI%3A%3AACL).

- `restricted_pages`

    Pages that only the addresses in `allow_ips` and `security.access_restricted_pages` may request, such as the
    `meta_data` dashboard that charts the access log.  Anyone else gets the same
    plain-text 403 as any other refused request, and does not see the page listed in
    the 300 response.  Default: `meta_data`.  An empty setting restricts nothing.
    A page that is restricted but not served is a 404 as before.  Command-line runs
    (no `REMOTE_ADDR`) are not restricted.

- `rate_limit_trusted_ips`

    Addresses never rate limited.  Default: `127.0.0.1` and `192.168.1.1`.

- `blacklist_countries`

    Two-letter country codes to refuse.  Default: `BY MD RU CN BR UY TR MA VE SA
    CY CO MX IN RS PK UA`.  Setting it replaces the list.  Check it against the
    countries that the site has visitors and data for: the author's two band
    portals list at most one band in any of these (Brazil, Cyprus, Uruguay, China).

- `vwflog`

    The path of the access log, a CSV file that the `meta_data` page reads.
    Default: `vwf.log` in the log directory [CGI::Info](https://metacpan.org/pod/CGI%3A%3AInfo) chooses.

- `root_dir`

    The site's own directory, as the environment variable of the same name, which
    wins.  When it is set, the output of pages other than the home page and mail
    sending is also saved, for a day, in `save_to` inside it, by [FCGI::Buffer](https://metacpan.org/pod/FCGI%3A%3ABuffer).

- `twitter`

    A Twitter handle, which gives the pages a tweet button.

- `SiteTitle`, `contact`, and any other key

    All of the configuration is available to the templates, so a site may put its
    own settings in it.  `SiteTitle` and `contact` in the example are only
    that.

- `syslog`

    Either a true value or a set of options.  It is passed to [CGI::Info](https://metacpan.org/pod/CGI%3A%3AInfo), to log
    to syslog, and each access record is also sent to syslog, with the facility
    `local0` and the level `info`.  The options `type`, `host`, `port`,
    `path` and `timeout` say how to reach the daemon, as for `setlogsock` in
    [Sys::Syslog](https://metacpan.org/pod/Sys%3A%3ASyslog); `server` is accepted for `host`.  `type` defaults to `udp`
    when a `host` is given and to `unix` when a `path` is.  With none of the
    three, or with a plain true value, the system's usual syslog is used.

    If a record cannot be sent the request is still served, and only the first
    failure is logged until a record is sent again.

- `DKIMSelector`, `DKIMKey`

    The selector and the private key file with which the mail the contact page
    sends is signed.  Without both it is sent unsigned.  See [Web::VWF::Mail](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AMail).
    The page script's own error email is configured separately, in `logger`.

List-valued settings (`supported_languages`, `allow_ips`,
`restricted_pages`, `rate_limit_trusted_ips`, `blacklist_countries`) may be written as one string
separated by commas or spaces, or as an element with one child for each value.

### `Logger`

The logging configuration, passed to [Log::Abstraction](https://metacpan.org/pod/Log%3A%3AAbstraction).  Its `sendmail`
sub-hash emails errors and warnings from the page script to an administrator,
and signs those emails with DKIM when it has a `dkim` sub-hash:

```
    <logger>
            <syslog>
                    <host>127.0.0.1</host>
                    <port>514</port>
                    <type>udp</type>
            </syslog>
            <sendmail>
                    <to>alerts@example.com</to>
                    <from>webmaster@example.com</from>
                    <subject>example.com: error in page.fcgi</subject>
                    <level>warn</level>
                    <dkim>
                            <domain>example.com</domain>
                            <selector>202611</selector>
                            <keyfile>/home/site/dkim/202611.private</keyfile>
                    </dkim>
            </sendmail>
    </logger>
```

`domain`, `selector` and `keyfile` are all required in `dkim`.  `domain`
is the domain the email is signed for, and it should be the domain of the
`from` address, as for `DKIMSelector` and `DKIMKey`.  `selector` is the
selector whose public key is published as `selector._domainkey.domain`.
`keyfile` is the path to the PEM private key.  Without a `dkim` sub-hash
the email is sent unsigned.  Signing uses [Mail::DKIM](https://metacpan.org/pod/Mail%3A%3ADKIM), which is recommended
rather than required: if it is not installed, or signing fails, the email is
still sent, unsigned, with a warning.  This setting needs Log::Abstraction 0.44
or later.  [Log::Abstraction](https://metacpan.org/pod/Log%3A%3AAbstraction) describes the other `logger` and `sendmail`
settings.

### `Recaptcha`

```
    <recaptcha>
            <enabled>1</enabled>
            <site_key>...</site_key>
            <secret_key>...</secret_key>
    </recaptcha>
```

Google reCAPTCHA, from [https://www.google.com/recaptcha/admin](https://www.google.com/recaptcha/admin).  When it is
enabled a client past the soft rate limit is shown a challenge instead of
being refused.  When it is not, the hard limit refuses with a plain-text `429`.

It also guards the forms: [Web::VWF::Display::index](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay%3A%3Aindex) (and any page that calls
["captcha\_valid" in Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay#captcha_valid)) refuses a request without a solved challenge,
so the form's template must show the widget when `recaptcha_site_key` is set.
Pair it with `csrf_valid`, which checks that the form came from this site.

### `Security`

- `security.rate_limiting.max_requests`

    Requests from one address in the `time_window` after which the CAPTCHA is
    shown.  Default: 100.

- `security.rate_limiting.max_requests_hard`

    After which the request is refused.  Default: one and a half times
    `max_requests`.  Requests answered with the CAPTCHA count towards it.

- `security.rate_limiting.time_window`

    A duration such as `60s` or `5 minutes`.  Default: `60s`.  Requests are
    counted in a window of this length, which starts with the first of them.

- `security.rate_limiting.captcha_bypass_duration`

    How long a solved CAPTCHA exempts the client from the limit.  Default: `300s`.

- `security.ids_threshold`

    The [CGI::IDS](https://metacpan.org/pod/CGI%3A%3AIDS) impact above which a request is treated as an attack, by both
    [Web::VWF::Allow](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AAllow) and [Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay).  Default: 8, which blocks the
    malformed and hostile parameters that fuzzers send while leaving ordinary queries,
    which score 0, alone.  A value that is not a number of zero or more is ignored.

- `security.csrf.enable`

    Set to `0` to turn off CSRF protection: pages with a form are then given no
    cookie, and the contact form is not checked.  Default: 1.

- `security.csrf.secret`

    The secret the CSRF tokens are signed with.  Without one a random secret is
    made for each process, so a form made by one worker is refused by another: set
    it on any site with a form, including the contact form.  Use a secret of your
    own, never the example's.  See [Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay).

- `security.access_restricted_pages`

    An element holding one `allow_from` child for each address that may request the
    restricted pages, in addition to `allow_ips`:

    ```
    <security>
        <access_restricted_pages>
            <allow_from>127.0.0.1</allow_from>
            <allow_from>192.0.2.10</allow_from>
        </access_restricted_pages>
    </security>
    ```

    Unlike `allow_ips`, these addresses get no other exemption from the access
    control, so this is the setting for the person who reads the dashboard.

- `security.content_security_policy`

    Sources to add to the `Content-Security-Policy` header, for scripts, images and
    so on that your own templates load from elsewhere.  See
    ["Content-Security-Policy" in Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay#Content-Security-Policy).

### `Throttle`

The per-address throttle used by [Web::VWF::Allow](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AAllow) and by
[Web::VWF::Display](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ADisplay).  They share one file but count separately, so each allows
`max_items`.  See [Web::VWF::Throttle](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AThrottle).

- `throttle.max_items`

    Requests allowed in the interval.  Default: 30.  A client over it is answered
    with a `429` and a `Retry-After` of `throttle.interval`, and is served again
    once that window has passed.  Set it low to stop a scanner: the sites and the
    example use 15 in 60 seconds, which is plenty for a person.

- `throttle.interval`

    The interval, in seconds.  Default: 90.

- `throttle.file`

    The file the counts are kept in.  Default: `throttle` in the temporary
    directory.

### Caches: `disc_cache` and `memory_cache`

```
    <disc_cache>
            <driver>File</driver>
            <root_dir>/var/tmp/cache</root_dir>
    </disc_cache>
```

The [CHI](https://metacpan.org/pod/CHI) caches.  `driver` is one of `Memory`, `BerkeleyDB`, `DBI`,
`Redis`, `Memcached`, `SharedMem`, `File` or `Null`.  Default for
`disc_cache`: `BerkeleyDB`, or `File` where that is not installed; for
`memory_cache`: `Memory`.  The other keys depend on the driver:

- `root_dir`

    For `File` and `BerkeleyDB`.  Overridden by `$CACHEDIR`, `$CACHE_DIR` and
    `$root_dir`, in that order.  It must exist and be writable unless one of the
    environment variables made it.

- `server` (or `host`) and `port`

    For `Memcached`: `host:port` pairs separated by commas, or a host with the
    port in `port`.  Default: `127.0.0.1:11211`.

- `connect`, `create_table`

    For `DBI`: the DSN, which is required, and whether to create the table
    (default: yes).

- `reconnect`, `every`, `encoding`, `redis_options`

    For `Redis`, which also takes `server` (or `host`) and `port` as above.

- `shm_key`, `shm_size`, `max_size`

    For `SharedMem`; `shm_key` is required.

- `global`, `datastore`

    For `Memory`; not both.

## Subroutines/Methods

### New

The configuration of a site, and the directory the server keeps it in.

**Parameters:**

- `directory` - The directory the server keeps the configuration of the
sites it serves in: one directory per site, named after the site, so that a site
reached as `example.com` is configured from `/usr/lib/vwf/example.com`.  Any
other root can be named here - `/etc/vwf`, `/usr/local/etc/vwf` - and the
default is `/usr/lib/vwf`.  Optional.
- `config_directory` - Another directory to look for the configuration
in, ahead of the usual ones.  It must exist.  Optional.
- `config_file` - The name of another configuration file, looked for in
the configuration directories and read after the others.  Optional.
- `config` - A hash of settings that replace those of the same top-level
name in the files.  An environment variable still beats them.  Optional.
- `info`, `logger` - Accepted but not used: `run` makes its own.

`directory` and `config_directory` can also be set at run time with
[Object::Configure](https://metacpan.org/pod/Object%3A%3AConfigure), for example with the environment variables
`Web__VWF__directory` and `Web__VWF__config_directory`.  What is set that way
wins over the argument.  No other argument is affected.  `config_directory`
must exist, and is not searched when `CONFIG_DIR` is set.

#### Api Specification

##### Input

```perl
    {
            directory => { type => 'string', optional => 1 },
            info => { type => 'object', optional => 1 },
            logger => { type => 'object', optional => 1 },
            config_directory => { type => 'string', optional => 1 },
            config_file => { type => 'string', optional => 1 },
            config => { type => 'hashref', optional => 1 },
    }
```

`new` croaks with `directory must be a string` when `directory` is a reference.

##### Output

```perl
    { type => 'object', isa => 'Web::VWF' }
```

### Run

Serve requests.  It accepts FastCGI requests one after another and sends each
one to the page named by `?page=`, as described in ["DESCRIPTION"](#description); an error in
one request is logged and does not end the worker.

The loop ends, and `run` returns, when the web server asks the worker to exit,
after a TERM or USR1 signal, or when the page script has been changed since the
worker started, so that the next request starts a worker with the new code.

When `REMOTE_ADDR` is not set, which is how the script is run from a command
line, there is no web server: `run` handles one request, built from the
command-line arguments such as `page=index`, turns caching off, takes the
language from `LANG` and prints debug logging to STDOUT among the response.

`run` refuses to run again from inside itself, and to run while the script is
still being compiled, which happens when something reads the page script as if
it were a configuration file.  It prints a message on STDERR and returns.

The value of a `csrf_token` parameter is not written to the access log or to
syslog.

If the access log (the `vwflog` setting) does not exist or is empty, it is
created with its header row before the page is rendered.  A log that cannot be
written does not stop the request.  The first failure is reported to the logger,
and no more until a record is written again.  Text in the access log and in
syslog is written as UTF-8.

Apart from `200` for a rendered page, and `304` from [FCGI::Buffer](https://metacpan.org/pod/FCGI%3A%3ABuffer) when the
client's copy is current, the responses are:

- `300` - no `page` was given; the pages are listed
- `302` - a reCAPTCHA was solved; the client is sent back to the page
- `400` - the page said that it does not know what to display
- `403` - access was refused by [Web::VWF::Allow](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AAllow), or the page failed
- `404` - the page is unknown or could not be constructed
- `429` - the client is over a rate limit, or a throttle (that of
[Web::VWF::Allow](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AAllow), or that of the page), with a `Retry-After`
- `500` - a module that the page needs is not installed

#### Api Specification

##### Input

```
    {}
```

##### Output

```perl
    { type => 'undef' }
```

### \_Directory

Internal: not part of the public interface.  The directory the server keeps this site's configuration in: what `new()` was
given, or `/usr/lib/vwf`.  [Web::VWF::Config](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AConfig) adds the site's own name to it.

#### Api Specification

##### Input

```
    {}
```

##### Output

```perl
    { type => 'string' }
```

### Sig\_Handler

Internal: not part of the public interface, though it is a plain function, not a
method.  The handler for TERM and USR1.  It sets the flag that makes `run` leave its loop and, if no
request is being handled, flushes the response cache and statistics, detaches
[Log::WarnDie](https://metacpan.org/pod/Log%3A%3AWarnDie) and exits at once.  Mid-request it only sets the flag, so the
response in flight is sent whole.

#### Api Specification

##### Input

```perl
    { signal => { type => 'string' } }
```

##### Output

```perl
    { type => 'undef' }
```

### Choose

Internal: a plain function.  Sends the `300 Multiple Choices` response: plain
text that lists `?page=` and the description of each page the site serves, with
a `Last-Modified` header from the page script.  The list is left out for
`HEAD`.  It does nothing when the status of the request is already not 200,
as for an unknown page, where the status line is sent elsewhere.

#### Api Specification

##### Input

```
    {}
```

##### Output

```perl
    { type => 'undef' }
```

### Duration\_Seconds

Internal: a plain function.  Converts a duration such as `60s`, `2 minutes` or
`90` to whole seconds, with [Time::Duration::Parse](https://metacpan.org/pod/Time%3A%3ADuration%3A%3AParse).  A string of digits is
already seconds.  One that cannot be parsed is logged as a warning, and
counts as 60 seconds.

#### Api Specification

##### Input

```perl
    { duration => { type => 'string' } }
```

##### Output

```perl
    { type => 'integer', min => 0 }
```

### Blacklisted

Internal: a plain function.  Takes the request's [CGI::Info](https://metacpan.org/pod/CGI%3A%3AInfo) and says whether
the request looks like an SQL injection attempt.  The address that sent one is
remembered by the worker, so its later requests are refused without scanning
them again.  It is only a filter for noise, see [Web::VWF::Blacklist](https://metacpan.org/pod/Web%3A%3AVWF%3A%3ABlacklist).  A
request of more than 8192 characters is not scanned.  There is nothing to check
without `REMOTE_ADDR`.  When it returns true the status of the request has been
set to 403.

#### Api Specification

##### Input

```perl
    { info => { type => 'object', isa => 'CGI::Info' } }
```

##### Output

```perl
    { type => 'boolean' }
```

### Filter

Internal: a plain function, registered with [Log::WarnDie](https://metacpan.org/pod/Log%3A%3AWarnDie).  Called with a
warning, returns false for the few harmless ones that are not worth logging
(two missing optional modules under [Net::OAuth](https://metacpan.org/pod/Net%3A%3AOAuth) and [NetAddr::IP](https://metacpan.org/pod/NetAddr%3A%3AIP), and an
`S_IFFIFO` message from Fcntl) and true for all the rest.

#### Api Specification

##### Input

```perl
    { message => { type => 'string' } }
```

##### Output

```perl
    { type => 'boolean' }
```

### \_Is\_Restricted\_Page

Internal: a plain function.  True if the page name is one of the site's
`restricted_pages`.  The name is cleaned as the dispatcher cleans it
(fragment, backslashes and non-word characters removed) and compared without
regard to case, so that `META_DATA` or `meta-data#x` cannot get past a check
that the page loader would accept.

#### Api Specification

##### Input

```perl
    { type => 'string', optional => 1 }
```

##### Output

```perl
    { type => 'boolean' }
```

### Send\_Error

Internal: a plain function.  Sends a short plain-text error response, and
records the status in the request's [CGI::Info](https://metacpan.org/pod/CGI%3A%3AInfo).  Takes a hash or a hashref:

- `status`

    The HTTP status code.  Required.

- `body`

    The text to send.  It is not sent for `HEAD`.

- `headers`

    Extra header lines, each ending in a newline, such as `Retry-After`.

- `buffered`

    True once [FCGI::Buffer](https://metacpan.org/pod/FCGI%3A%3ABuffer) is capturing the output: it sends the `Status` line
    itself, so this does not.

#### Api Specification

##### Input

```perl
    {
            status => { type => 'integer', min => 100, max => 599 },
            body => { type => 'string', optional => 1 },
            headers => { type => 'string', optional => 1 },
            buffered => { type => 'boolean', optional => 1 },
    }
```

##### Output

```perl
    { type => 'integer', value => 1 }
```

## How to View Data on the Web Traffic

Every request a site handles is one line in its access log (the `vwflog`
setting; see ["Other settings"](#other-settings)): the site's name, the time, the client's
address and country, the kind of client (`web`, `mobile`, `search`,
`robot`), the language, the HTTP status, the template used, the arguments, any
messages or error, and how long the request took in milliseconds.  The
`meta_data` page shows a few counts.  To see more - who the visitors are, when
they come, which pages they read, where in the world they are, and which of them
look like people - read the log with [Database::BI](https://metacpan.org/pod/Database%3A%3ABI) (0.028.0 or later), a web
application that turns data files into charts, tables and maps.

The log needs no preparation.  It is an ordinary CSV file; it holds every site
on the server, one after another, so the recipe below keeps only one site's rows.

- 1. Install Database::BI on your own computer, not on the web server.

    ```
    cpanm Database::BI
    ```

    It reads the log over SSH, so it needs a login on the server that works without
    asking for a password (a key in `ssh-agent`, say).  It never writes to the
    server.

- 2. For the map, fetch two free files of address ranges.

    The log says where a client is only as a country code.  To put a visitor on a
    map, DB-IP's free _IP to City Lite_ and _IP to ASN Lite_ downloads
    ([https://db-ip.com/db/lite.php](https://db-ip.com/db/lite.php), CC BY 4.0, so credit DB-IP) turn an address
    into a place.  Save them in a folder called `dbip` in your home directory.  Leave
    this step, and the `addresses` and `lookup` lines of the recipe, out if the map
    is not wanted.

- 3. Save the recipe below as `bandsman.recipe`.

    Change `bandsman.com` to your site's name (the first column of the log), and
    `LOG` to the login and the place of the log on the server.  The rotated copies
    that `logrotate` makes (`vwf.log.1.gz`, `vwf.log.2.gz`, and so on) are read
    too; Database::BI unzips each as it is read.  Delete the `stack` lines for any the
    server does not keep.

- 4. Run it.

    ```
    database-bi
    # open http://127.0.0.1:3000/recipes, paste the recipe, click Check, then Run
    ```

    or, for a cron job that keeps the page up to date,

    ```
    bi-recipe bandsman.recipe
    ```

    Running it again reads the log again and brings the same page up to date, in
    place.

### The Recipe

```
# What the Web::VWF access log says about bandsman.com.
#
# The log is read where it is, over SFTP, as the user named in LOG, and so are
# the rotated copies (vwf.log.1.gz to vwf.log.5.gz), which are gzipped: they are
# unzipped here as they are read.  It holds every site on the server, so each
# card keeps only this site's rows.  If the server keeps fewer rotated logs, delete
# the stack lines for the ones it does not.

recipe "bandsman.com traffic"

set SITE "bandsman.com"
set LOG "me@bandsman.com:/var/log/bandsman.com/vwf.log"

data file "$LOG"
stack file "$LOG.1.gz"
stack file "$LOG.2.gz"
stack file "$LOG.3.gz"
stack file "$LOG.4.gz"
stack file "$LOG.5.gz"

# Where each address is, from DB-IP's free city and network files (CC BY 4.0,
# https://db-ip.com/db/lite.php), which are in ~/dbip.  The first run reads the
# city file once (about 15 seconds); after that only new addresses are looked up.
addresses "$TMPDIR/vwf-places.csv" from IP
    ranges "~/dbip/dbip-city-lite*.csv.gz"
        columns -, geo_country, region, city, latitude, longitude
    ranges "~/dbip/dbip-asn-lite-*.csv.gz"
        columns asn, owner
lookup places file "$TMPDIR/vwf-places.csv" key ip column IP

field day = substr(time, 0, 10)
field hour_of_day = hour(time)
# A request refused before a page was drawn (a 403) has no template, so its
# page is read from the request's arguments (page=people) instead; "(none)"
# is left for a request that named no page.
field page = coalesce(rx(template, '([^/]+)\.tmpl$'), rx(args, 'page=([^;]+)'), "(none)")
field outcome = if(http_code >= 400, "refused", "served")

# Who is asking, for the map: a person (web or mobile, and let in), a search
# engine (type search), or a robot or a refused request.
field visitor = if(http_code >= 400, "robot or refused", if(type = "robot", "robot or refused", if(type = "search", "search engine", "person")))

canvas "bandsman.com: what the log shows"
    text "bandsman.com traffic, from the Web::VWF log"
        size 20
        bold
    bar "Requests a day"
        category day
        value rows
        where domain_name is "$SITE"
        width half
    bar "Requests by hour of the day"
        category hour_of_day
        value rows
        where domain_name is "$SITE"
        width half
    pie "Who is asking (web, mobile, search engine, robot)"
        category type
        where domain_name is "$SITE"
        width third
    pie "Served or refused"
        category outcome
        where domain_name is "$SITE"
        width third
    pie "Language"
        category language
        where domain_name is "$SITE"
        width third
    bar "Busiest pages"
        category page
        value rows
        top 10
        horizontal
        where domain_name is "$SITE"
        where page is not "(none)"
        width half
    bar "Slowest pages (average milliseconds)"
        category page
        value avg of duration_ms
        top 10
        horizontal
        where domain_name is "$SITE"
        where page is not "(none)"
        width half
    map "Where the visitors are"
        latitude latitude
        longitude longitude
        colour visitor
        colour rule "person" #2e7d32
        colour rule "search engine" #1565c0
        colour rule "robot or refused" #c62828
        colour default #757575
        popup city, geo_country, visitor, type, http_code
        where domain_name is "$SITE"
        width full
        height 4
    bar "Visitors by country"
        category country
        value rows
        top 10
        where domain_name is "$SITE"
        width half
    bar "Visitors by address (the heaviest users)"
        category IP
        value rows
        top 10
        where domain_name is "$SITE"
        width half
    table "Refused or failed requests"
        columns time, IP, country, type, http_code, args, messages, error
        where domain_name is "$SITE"
        where http_code >= 400
    table "Requests that logged a message or error"
        columns time, IP, page, args, messages, error
        where domain_name is "$SITE"
        where error is not empty
```

### What You See

One page of charts and tables:

- Requests a day, and by hour of the day.
- Who is asking: people on a computer (`web`) or a phone (`mobile`),
search engines and robots; and which requests were served and which refused.
- The language of each request.
- The busiest pages, and the slowest, by average milliseconds.
- A map of the visitors, coloured by who they look like: green for a person
(a `web` or `mobile` client that was let in), blue for a search engine, red for
a robot or for any request that was refused.  Click a marker for the city, the
country and the kind of client behind it.  Many visitors in one place share a
marker.
- The countries and the addresses with the most requests.
- Two tables: the requests that were refused (status 400 or more), with the
address, country and arguments of each, and the requests that logged an error.

A request counts as _legitimate_ here when its client is a `web` or `mobile`
one and it was let in.  The server decides the kind of client and refuses
(`403`) what its access rules deny, so a robot that pretends to be a browser is
shown as a person.  To read it differently, change the `visitor` line of the
recipe, which is the whole rule.  Use the _Recipes_ page's _Check_ button to
test a change without running it.

Every card is an ordinary Database::BI card, so click one to filter, sort or
export its rows.

## Limitations

- An error thrown while a page is being rendered gives the client an empty
`200` response, and no line in the access log.
- The rate-limit and throttle counts are not updated atomically, and with
the default `Memory` cache each worker counts on its own.
- The SQL-injection filter can match ordinary text such as "order by", and
then refuses that address for the life of the worker.
- A response served from the [FCGI::Buffer](https://metacpan.org/pod/FCGI%3A%3ABuffer) cache is not written to the
access log, so the `meta_data` counts are too low.
- Loading this module sets `PATH` to Unix directories (except on
Windows), and turns on
[Carp::Always](https://metacpan.org/pod/Carp%3A%3AAlways) and [CGI::Carp](https://metacpan.org/pod/CGI%3A%3ACarp)'s `fatalsToBrowser`, which can show internal
details to a client.
- The `lint_content` CGI parameter lets any client turn on HTML checking.
- [CGI::Alert](https://metacpan.org/pod/CGI%3A%3AAlert), which mails the administrator when a request dies or warns,
is recommended and not required, because it cannot be installed on Windows.  It
is loaded when it is installed, except on Windows.  Without it, nothing is mailed.
Error email sent by the logger's `sendmail` backend is DKIM-signed when
`logger.sendmail.dkim` is set.
- On Windows, `Web::VWF::Utils` works around Locale::Object::DB (it drops the
drive letter) and XML::Simple (its SAX driver fails when XML::Parser cannot be
loaded); see [Web::VWF::Utils](https://metacpan.org/pod/Web%3A%3AVWF%3A%3AUtils).  CGI::Info ignores an environment variable such as
`SCRIPT_FILENAME` that holds a `~`, as a Windows short path (`RUNNER~1`) does.

## See Also

- [Configure an Object at Runtime](https://metacpan.org/pod/Object%3A%3AConfigure)
- [Test Dashboard](https://nigelhorne.github.io/Web-VWF/coverage/)

## Author

Nigel Horne, `<njh at nigelhorne.com>`

## Licence and Copyright

Copyright 2026 Nigel Horne.

Usage is subject to the GPL2 licence terms.
If you use it,
please let me know.
