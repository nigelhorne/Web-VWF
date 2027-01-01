#!/usr/bin/env perl

# Black-box unit tests for the public API of Web::VWF modules, written from
# the POD alone.  Modules are covered one at a time, in this order:
#
#	Web::VWF::Blacklist, Web::VWF::CAPTCHA, Web::VWF::Plugin::JSON,
#	Web::VWF::Mail, Web::VWF::Utils
#
# Strategy:
#   * Every collaborator that leaves the process (Google, sendmail's own
#     delivery, DBI, CHI construction) is replaced with Test::Mockingbird, or
#     with a shell script in a scratch directory, so nothing touches the
#     network and nothing is delivered.
#   * Every message and return state that the POD (or the code that the POD
#     describes) promises is entered in %LEDGER first.  A subtest deletes the
#     entry when it has seen that state happen, and the last test fails if any
#     entry is left, so a new documented state cannot go untested unnoticed.
#   * Each routine is also run between a set of sentinel values in $@, $_ and
#     a pending alarm(), which it must leave as it found them.

use strict;
use warnings;

# time() is overridden before any module under test is compiled, so that a
# remembered verdict or a throttle window can be moved on without waiting.  It
# is the real clock until a test sets $FAKE_TIME.
our $FAKE_TIME;
BEGIN {
	*CORE::GLOBAL::time = sub () { defined($FAKE_TIME) ? $FAKE_TIME : CORE::time() };
}

use Test::Most;
use Test::Mockingbird;
use Test::Returns;

use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use FindBin qw($Bin);
use Readonly;

use lib File::Spec->catdir($Bin, File::Spec->updir(), 'lib');

# Loaded up front so that a mock installed later is not overwritten by a
# run-time require inside the code under test
use CGI::IDS ();
use CHI ();
use DBI ();
use HTTP::Response ();
use JSON::MaybeXS ();
use LWP::UserAgent ();

# Mail::DKIM is only recommended, so it may be missing.  The tests that need a
# signer replace it with a mock, which has to have something to replace, so a
# stand-in with the same name is defined when the real one is absent.  The one
# test that makes a real signature skips itself in that case.
our $HAVE_REAL_DKIM;
BEGIN {
	$HAVE_REAL_DKIM = eval { require Mail::DKIM::Signer; 1 } ? 1 : 0;
	if(!$HAVE_REAL_DKIM) {
		delete $INC{'Mail/DKIM/Signer.pm'};
		$INC{'Mail/DKIM/Signer.pm'} = 'stand-in';
		eval q{ package Mail::DKIM::Signer; sub new { die "Mail::DKIM is not installed\n" } 1 } or die $@;
	}
}

use Data::Throttler ();
use DateTime ();
use LWP::Simple::WithCache ();
use YAML ();

use Web::VWF::Allow;
use Web::VWF::Blacklist;
use Web::VWF::CAPTCHA;
use Web::VWF::Mail;
use Web::VWF::Plugin::JSON;
use Web::VWF::Throttle;
use Web::VWF::Utils qw(create_disc_cache create_memory_cache redact_config env_cache_dir log_environment ids_threshold);

# ---------------------------------------------------------------------------
# Fixed values.  Addresses come from the RFC 5737 documentation ranges.
# ---------------------------------------------------------------------------
Readonly my %CFG => (
	client_ip => '203.0.113.7',
	site_key => 'site-key-value',
	secret_key => 'secret-key-value',
	token => 'a-token-from-the-widget',
	verify_url => 'https://www.google.com/recaptcha/api/siteverify',
	verify_timeout => 10,
	from => 'no-reply@example.com',
	domain => 'example.com',
	selector => '202612',
	alarm_seconds => 600,
	default_ids_threshold => 8,
	redacted => '[REDACTED]',
	too_deep => '[TOO DEEP]',
	max_depth => 20,
	port_max => 65535,
	london_lat => 51.5074,
	london_lon => -0.1278,
	paris_lat => 48.8566,
	paris_lon => 2.3522,
	km_per_mile => 1.609344,
	km_per_degree_equator => 6371 * 3.14159265358979 / 180,
	london_paris_km_min => 340,
	london_paris_km_max => 348,
);

my $SCRATCH = tempdir(CLEANUP => 1);

# ---------------------------------------------------------------------------
# The ledger: every documented message or return state, and the subtest that
# is expected to trigger it.  See the last test.
# ---------------------------------------------------------------------------
my %LEDGER = map { $_ => 1 } (
	'Blacklist::new: Invalid country code',
	'Blacklist::new: default list',
	'Blacklist::new: arrayref',
	'Blacklist::new: string',
	'Blacklist::new: hashref',
	'Blacklist::new: empty hashref blocks nobody',
	'Blacklist::is_blocked: 1',
	'Blacklist::is_blocked: 0',
	'Blacklist::is_blocked: undef is never blocked',
	'Blacklist::countries: sorted upper case',
	'CAPTCHA::new: site_key required',
	'CAPTCHA::new: secret_key required',
	'CAPTCHA::verify: no token returns 0',
	'CAPTCHA::verify: HTTP failure returns 0',
	'CAPTCHA::verify: unparsable reply returns 0',
	'CAPTCHA::verify: success returns 1',
	'CAPTCHA::verify: refused answer returns 0',
	'CAPTCHA::verify: ten second timeout',
	'CAPTCHA::get_site_key: returns key',
	'JSON::new: vmethods defined',
	'JSON::new: options applied',
	'JSON::new: unknown option ignored',
	'JSON::new: plain argument ignored',
	'JSON::json: encodes',
	'JSON::json_decode: decodes',
	'JSON::json_decode: dies on non-JSON',
	'Mail::new: from is required',
	'Mail::new: from is not a valid envelope sender',
	'Mail::print: returns 1',
	'Mail::close: sent unsigned returns 1',
	'Mail::close: signed returns 1',
	'Mail::close: second call does not resend',
	'Mail::close: Cannot run',
	'Mail::close: sendmail failure status returns 0',
	'Mail::close: DKIM key is not readable',
	'Mail::close: Cannot create DKIM signer',
	'Mail::close: DKIM signing produced no signature',
	'Utils::create_memory_cache: returns CHI object',
	'Utils::create_memory_cache: default driver logged',
	'Utils::create_memory_cache: fallback logged',
	'Utils::create_disc_cache: File driver in CACHEDIR',
	'Utils::create_cache: config is not optional',
	'Utils::create_cache: Failed to create',
	'Utils::create_cache: Cache configuration must be a hash reference',
	'Utils::create_cache: Invalid driver',
	'Utils::create_cache: port must be a positive integer',
	'Utils::create_cache: Port must be between 1 and 65535',
	'Utils::create_cache: cannot have both global and datastore',
	'Utils::create_cache: File-based cache drivers require root_dir',
	'Utils::create_cache: Root directory does not exist or is not writable',
	'Utils::create_cache: DBI driver requires connect',
	'Utils::create_cache: SharedMem driver requires shm_key',
	'Utils::create_cache: Port not specified',
	'Utils::create_cache: Invalid server format',
	'Utils::create_cache: Invalid port number',
	'Utils::env_cache_dir: CACHEDIR first',
	'Utils::env_cache_dir: CACHE_DIR second',
	'Utils::env_cache_dir: undef when unset or empty',
	'Utils::ids_threshold: configured value',
	'Utils::ids_threshold: default of 8',
	'Utils::redact_config: secrets masked',
	'Utils::redact_config: [TOO DEEP]',
	'Utils::redact_config: original untouched',
	'Utils::log_environment: one line per variable',
	'Utils::distance: kilometres',
	'Utils::distance: identical points are 0',
	'Utils::distance: lat1 must be defined',
	'Utils::distance: lon2 must be numeric',
	'Utils::distance: Latitude must be between -90 and 90 degrees',
	'Utils::distance: Longitude must be between -180 and 180 degrees',
	'Utils::distance: Unknown unit',
	'Allow::allow: 1 when not a CGI',
	'Allow::allow: 1 and logged when info is not given',
	'Allow::allow: carp when info is not given and no logger',
	'Allow::allow: 1 when allowed',
	'Allow::allow: cached verdict',
	'Allow::allow: refusal then 0 for five minutes',
	'Allow::allow: verdict forgotten after five minutes',
	'Allow::allow: blacklisted robot',
	'Allow::allow: has been throttled',
	'Allow::allow: throttled is remembered for the interval, with 429',
	'Allow::allow: blocked connexion from country',
	'Allow::allow: country exemptions',
	'Allow::allow: IDS blocked connexion',
	'Allow::allow: IDS noticed but allowed',
	'Allow::allow: /etc/passwd returns 0',
	'Allow::allow: IDS only scans a GET with parameters',
	'Allow::allow: Blocked trawler',
	'Allow::allow: Blocked shellshocker',
	'Allow::allow: Blocked attacker',
	'Allow::allow: Dshield blocked connexion',
	'Allow::allow: Either cache or config must be given',
	'Allow::allow: Dshield list downloaded and cached',
	'Allow::allow: Dshield list from the cache',
	'Allow::allow: Dshield empty cache entry is reread',
	'Allow::allow: Couldn\'t download',
	'Allow::allow: DShield sent something other than its feed',
	'Allow::allow: Couldn\'t parse the DShield feed',
	'Allow::allow: DShield failure is remembered',
	'Allow::allow: Blocking possible jqic',
	'Allow::allow: search engines skip the crawler checks',
	'Throttle::over_limit: 0 under the limit',
	'Throttle::over_limit: 1 over the limit',
	'Throttle::over_limit: window expires',
	'Throttle::over_limit: settings and defaults',
	'Throttle::over_limit: Not throttling',
	'Throttle::load: no handle falls back to the parent',
	'Throttle::load: chain restored',
	'Throttle::load: unusable store has no chain',
	'Throttle::backend_store_ok: true',
	'Throttle::backend_store_ok: false',
	'Throttle::_chain_is_usable: usable',
	'Throttle::_chain_is_usable: unusable',
	'Throttle::save: no handle falls back to the parent',
	'Throttle::save: rewritten in place',
	'Throttle::save: Cannot rewind',
	'Throttle::save: Cannot truncate',
);

# Mark a documented state as exercised.  An unknown name is a typo in this
# file, which would otherwise hide a state that is never really tested.
sub seen {
	my $state = shift;

	if(!delete $LEDGER{$state}) {
		fail("ledger has no entry '$state'");
	}
	return;
}

# Run $code with sentinel values in $@, $_ and a pending alarm, and check that
# it left them alone.  $! is not checked: any successful system call may
# change errno, so it says nothing about the code under test.
sub preserves_globals {
	my ($label, $code) = @_;

	my $alarm_fired = 0;
	local $SIG{ALRM} = sub { $alarm_fired = 1 };
	local $@ = 'sentinel error';
	local $_ = 'sentinel topic';

	alarm($CFG{alarm_seconds});
	my @result = eval { $code->() };
	my $error = $@;
	my $remaining = alarm(0);

	# $@ is not checked here, because the eval above resets it; keeps_dollar_at()
	# does that.
	is($_, 'sentinel topic', "$label: \$_ is not changed");
	cmp_ok($remaining, '>', 0, "$label: the pending alarm is not cancelled");
	is($alarm_fired, 0, "$label: the alarm did not fire");
	diag("$label: error text '$error'") if($ENV{TEST_VERBOSE} && $error);

	return wantarray ? @result : $result[-1];
}

# Check that $@ survives a call.  The eval wrapper in preserves_globals cannot
# do this, because eval resets $@ itself.
sub keeps_dollar_at {
	my ($label, $code) = @_;

	local $@ = 'sentinel error';
	$code->();
	is($@, 'sentinel error', "$label: \$@ is not changed");

	return;
}

# A logger that records what it is told, by level
{
	package Local::Logger;

	sub new { return bless { lines => [] }, shift }
	sub _add { my ($self, $level, @msg) = @_; push @{$self->{lines}}, [$level, join('', @msg)]; return }
	sub trace { my $s = shift; return $s->_add('trace', @_) }
	sub debug { my $s = shift; return $s->_add('debug', @_) }
	sub info { my $s = shift; return $s->_add('info', @_) }
	sub warn { my $s = shift; return $s->_add('warn', @_) }
	sub error { my $s = shift; return $s->_add('error', @_) }
	sub messages { my ($self, $level) = @_; return map { $_->[1] } grep { $_->[0] eq $level } @{$self->{lines}} }
}

# ===========================================================================
# Web::VWF::Blacklist
# ===========================================================================
subtest 'Web::VWF::Blacklist' => sub {
	subtest 'new: every documented form of countries' => sub {
		my $default = Web::VWF::Blacklist->new();
		isa_ok($default, 'Web::VWF::Blacklist');
		ok(scalar(@{$default->countries()}) > 0, 'the built-in list is not empty');
		ok($default->is_blocked('CN'), 'the built-in list blocks CN');
		seen('Blacklist::new: default list');

		my $array = Web::VWF::Blacklist->new(countries => [qw(fr de)]);
		is_deeply($array->countries(), [qw(DE FR)], 'an arrayref is accepted and upper-cased');
		seen('Blacklist::new: arrayref');

		my $string = Web::VWF::Blacklist->new(countries => 'fr, de  it');
		is_deeply($string->countries(), [qw(DE FR IT)], 'comma and space separators both work');
		seen('Blacklist::new: string');

		my $hash = Web::VWF::Blacklist->new(countries => { a => 'FR', b => [qw(DE IT)] });
		is_deeply($hash->countries(), [qw(DE FR IT)], 'a hashref of codes and arrayrefs, as XML gives');
		seen('Blacklist::new: hashref');

		my $none = Web::VWF::Blacklist->new(countries => {});
		is_deeply($none->countries(), [], 'an empty hashref blocks nobody');
		ok(!$none->is_blocked('CN'), 'and so CN is not blocked');
		seen('Blacklist::new: empty hashref blocks nobody');

		my $hashref_args = Web::VWF::Blacklist->new({ countries => ['gb'] });
		is_deeply($hashref_args->countries(), ['GB'], 'the arguments may be a hashref');

		returns_ok($default, { type => 'object', isa => 'Web::VWF::Blacklist' }, 'new returns an object');
	};

	subtest 'new: independent objects' => sub {
		my $one = Web::VWF::Blacklist->new(countries => ['FR']);
		my $two = Web::VWF::Blacklist->new(countries => ['DE']);
		ok(!$one->is_blocked('DE'), 'the first object does not see the second one\'s list');
		ok(!$two->is_blocked('FR'), 'nor the other way round');
	};

	subtest 'new: invalid codes croak with the documented message' => sub {
		foreach my $bad ('X', 'USA', '1A', 'A-') {
			throws_ok { Web::VWF::Blacklist->new(countries => [$bad]) }
				qr/\AInvalid country code '\Q$bad\E' in the blacklist at /,
				"'$bad' is refused";
		}
		seen('Blacklist::new: Invalid country code');
	};

	subtest 'is_blocked' => sub {
		my $bl = Web::VWF::Blacklist->new(countries => ['CN']);

		is($bl->is_blocked('cn'), 1, 'a code is matched in any case');
		returns_is($bl->is_blocked('CN'), { type => 'integer', min => 1, max => 1 }, 'blocked is 1');
		seen('Blacklist::is_blocked: 1');

		is($bl->is_blocked('GB'), 0, 'an unlisted country is 0');
		seen('Blacklist::is_blocked: 0');

		is($bl->is_blocked(undef), 0, 'undef (GeoIP failure) is never blocked');
		is($bl->is_blocked(''), 0, 'an empty string is never blocked');
		seen('Blacklist::is_blocked: undef is never blocked');

		preserves_globals('is_blocked', sub { $bl->is_blocked('CN') });
		keeps_dollar_at('is_blocked', sub { $bl->is_blocked('CN') });
	};

	subtest 'countries' => sub {
		my $list = Web::VWF::Blacklist->new(countries => 'ru cn')->countries();
		is_deeply($list, [qw(CN RU)], 'sorted and upper case');
		returns_ok($list, { type => 'arrayref', element_type => 'string' }, 'an arrayref of strings');
		seen('Blacklist::countries: sorted upper case');

		keeps_dollar_at('countries', sub { Web::VWF::Blacklist->new()->countries() });
	};
};

# ===========================================================================
# Web::VWF::CAPTCHA
# ===========================================================================
{
	# Stands in for LWP::UserAgent: records how it was built and what was
	# posted, and hands back whatever the test has queued.
	package Local::UA;

	our (@NEW_ARGS, @POSTED, $RESPONSE);

	sub new { my ($class, @args) = @_; @NEW_ARGS = @args; return bless {}, $class }
	sub post { my ($self, $url, $form) = @_; push @POSTED, [$url, $form]; return $RESPONSE }
}

subtest 'Web::VWF::CAPTCHA' => sub {
	mock 'LWP::UserAgent::new' => sub { return Local::UA::new(@_) };
	mock 'LWP::UserAgent::post' => sub { return Local::UA::post(@_) };

	my $new = sub {
		my %extra = @_;
		return Web::VWF::CAPTCHA->new(site_key => $CFG{site_key}, secret_key => $CFG{secret_key}, %extra);
	};
	my $reply = sub {
		my ($code, $body) = @_;
		return HTTP::Response->new($code, $code == 200 ? 'OK' : 'Failed', undef, $body);
	};

	subtest 'new' => sub {
		my $captcha = $new->();
		returns_ok($captcha, { type => 'object', isa => 'Web::VWF::CAPTCHA' }, 'an object');

		throws_ok { Web::VWF::CAPTCHA->new(secret_key => 's') } qr/\Asite_key required at /, 'site_key is required';
		seen('CAPTCHA::new: site_key required');

		throws_ok { Web::VWF::CAPTCHA->new(site_key => 'k') } qr/\Asecret_key required at /, 'secret_key is required';
		seen('CAPTCHA::new: secret_key required');

		throws_ok { Web::VWF::CAPTCHA->new(site_key => '', secret_key => 's') } qr/site_key required/, 'an empty site_key is missing';
	};

	subtest 'get_site_key' => sub {
		my $key = $new->()->get_site_key();
		is($key, $CFG{site_key}, 'the key it was built with');
		returns_ok($key, { type => 'string' }, 'a string');
		seen('CAPTCHA::get_site_key: returns key');
	};

	subtest 'verify: no token is a failed verification, with no request made' => sub {
		@Local::UA::POSTED = ();
		foreach my $token (undef, '', 0) {
			is($new->()->verify($token, $CFG{client_ip}), 0, 'a missing token is 0');
		}
		is(scalar(@Local::UA::POSTED), 0, 'nothing was sent to Google');
		seen('CAPTCHA::verify: no token returns 0');
	};

	subtest 'verify: Google says yes' => sub {
		my $logger = Local::Logger->new();
		@Local::UA::POSTED = ();
		$Local::UA::RESPONSE = $reply->(200, '{"success":true}');

		my $ok = preserves_globals('verify', sub { $new->(logger => $logger)->verify($CFG{token}, $CFG{client_ip}) });
		is($ok, 1, 'success is 1');
		returns_is($ok, { type => 'integer', min => 1, max => 1 }, 'success is the integer 1');

		is(scalar(@Local::UA::POSTED), 1, 'one request');
		my ($url, $form) = @{$Local::UA::POSTED[0]};
		is($url, $CFG{verify_url}, 'sent to the siteverify URL');
		is_deeply($form, { secret => $CFG{secret_key}, response => $CFG{token}, remoteip => $CFG{client_ip} },
			'with the secret, the answer and the client address');
		is_deeply([$logger->messages('info')], ["reCAPTCHA verification successful for $CFG{client_ip}"], 'logged at info');
		seen('CAPTCHA::verify: success returns 1');

		is_deeply({@Local::UA::NEW_ARGS}, { timeout => $CFG{verify_timeout} }, 'Google is given ten seconds');
		seen('CAPTCHA::verify: ten second timeout');

		keeps_dollar_at('verify', sub { $new->()->verify($CFG{token}, $CFG{client_ip}) });
	};

	subtest 'verify: Google says no' => sub {
		my $logger = Local::Logger->new();
		$Local::UA::RESPONSE = $reply->(200, '{"success":false,"error-codes":["timeout-or-duplicate","invalid-input-response"]}');

		is($new->(logger => $logger)->verify($CFG{token}, $CFG{client_ip}), 0, 'a refused answer is 0');
		is_deeply([$logger->messages('warn')],
			["reCAPTCHA verification failed for $CFG{client_ip}: timeout-or-duplicate, invalid-input-response"],
			'the error codes are logged at warn');
		seen('CAPTCHA::verify: refused answer returns 0');

		$logger = Local::Logger->new();
		$Local::UA::RESPONSE = $reply->(200, '{"success":false}');
		is($new->(logger => $logger)->verify($CFG{token}), 0, 'a refusal with no error codes is still 0');
		is_deeply([$logger->messages('warn')], ['reCAPTCHA verification failed for unknown: '],
			'an unspecified address is logged as unknown');
	};

	subtest 'verify: transport and reply failures are 0, not errors' => sub {
		my $logger = Local::Logger->new();
		$Local::UA::RESPONSE = $reply->(500, '');
		is($new->(logger => $logger)->verify($CFG{token}, $CFG{client_ip}), 0, 'an HTTP error is 0');
		is_deeply([$logger->messages('error')], ['reCAPTCHA verification failed: 500 Failed'], 'the status line is logged');
		seen('CAPTCHA::verify: HTTP failure returns 0');

		$logger = Local::Logger->new();
		foreach my $body ('not json at all', '[1,2,3]', '"a string"', '') {
			$Local::UA::RESPONSE = $reply->(200, $body);
			lives_ok { is($new->(logger => $logger)->verify($CFG{token}, $CFG{client_ip}), 0, "reply '$body' is 0") }
				"reply '$body' does not die";
		}
		is_deeply([$logger->messages('error')],
			[("reCAPTCHA verification failed: unparsable reply from $CFG{client_ip}") x 4],
			'each is logged as unparsable');
		seen('CAPTCHA::verify: unparsable reply returns 0');

		# Without a logger every path above must still work
		$Local::UA::RESPONSE = $reply->(500, '');
		is($new->()->verify($CFG{token}), 0, 'no logger: an HTTP error is 0');
		$Local::UA::RESPONSE = $reply->(200, 'junk');
		is($new->()->verify($CFG{token}), 0, 'no logger: junk is 0');
		$Local::UA::RESPONSE = $reply->(200, '{"success":false}');
		is($new->()->verify($CFG{token}), 0, 'no logger: a refusal is 0');
		$Local::UA::RESPONSE = $reply->(200, '{"success":true}');
		is($new->()->verify($CFG{token}), 1, 'no logger: success is 1');

		# Each failure path, with the sentinel values in place
		$Local::UA::RESPONSE = $reply->(200, 'junk');
		preserves_globals('verify (unparsable)', sub { $new->()->verify($CFG{token}, $CFG{client_ip}) });
		keeps_dollar_at('verify (unparsable)', sub { $new->()->verify($CFG{token}, $CFG{client_ip}) });
	};

	restore_all();
};

# ===========================================================================
# Web::VWF::Plugin::JSON
# ===========================================================================
{
	# Just enough of Template::Context: it keeps the virtual methods defined
	package Local::Context;

	sub new { return bless { vmethods => {} }, shift }
	sub define_vmethod { my ($self, $type, $name, $code) = @_; $self->{vmethods}{$type}{$name} = $code; return }
}

subtest 'Web::VWF::Plugin::JSON' => sub {
	subtest 'new: the json virtual method is defined for hash, list and scalar' => sub {
		my $context = Local::Context->new();
		my $plugin = Web::VWF::Plugin::JSON->new($context, { canonical => 1 });

		isa_ok($plugin, 'Web::VWF::Plugin::JSON');
		isa_ok($plugin, 'Template::Plugin');
		is_deeply([sort keys %{$context->{vmethods}}], [qw(hash list scalar)], 'all three types');

		is($context->{vmethods}{hash}{json}->({ b => 1, a => [1] }), '{"a":[1],"b":1}', '.json on a hash');
		is($context->{vmethods}{list}{json}->([1, 'two']), '[1,"two"]', '.json on a list');
		is($context->{vmethods}{scalar}{json}->('text'), '"text"', '.json on a scalar (allow_nonref)');
		seen('JSON::new: vmethods defined');
	};

	subtest 'new: options are method names with the value to call them with' => sub {
		my $compact = Web::VWF::Plugin::JSON->new(Local::Context->new(), { canonical => 1 });
		my $pretty = Web::VWF::Plugin::JSON->new(Local::Context->new(), { canonical => 1, pretty => 1 });

		unlike($compact->json({ a => 1 }), qr/\n.*\n/s, 'compact output has no indentation');
		like($pretty->json({ a => 1 }), qr/\n\s+"a"\s*:\s*1\n/, 'pretty output is indented');
		seen('JSON::new: options applied');

		my $plugin;
		lives_ok { $plugin = Web::VWF::Plugin::JSON->new(Local::Context->new(), { no_such_option => 1, canonical => 1 }) }
			'an option the encoder does not have is ignored';
		is($plugin->json({ a => 1 }), '{"a":1}', 'and the others still apply');
		seen('JSON::new: unknown option ignored');

		my $plain = Web::VWF::Plugin::JSON->new(Local::Context->new(), 'pretty');
		unlike($plain->json({ a => 1 }), qr/\n.*\n/s, 'a single plain argument is not taken for options');
		seen('JSON::new: plain argument ignored');
	};

	subtest 'json' => sub {
		my $plugin = Web::VWF::Plugin::JSON->new(Local::Context->new(), { canonical => 1 });

		is($plugin->json({ b => [1, 2], a => undef }), '{"a":null,"b":[1,2]}', 'a structure');
		is($plugin->json('x'), '"x"', 'a non-reference value is encoded too');
		is($plugin->json(undef), 'null', 'undef is null');
		returns_ok($plugin->json([]), { type => 'string' }, 'the JSON text is a string');
		seen('JSON::json: encodes');

		keeps_dollar_at('json', sub { $plugin->json({ a => 1 }) });
		preserves_globals('json', sub { $plugin->json({ a => 1 }) });
	};

	subtest 'json_decode' => sub {
		my $plugin = Web::VWF::Plugin::JSON->new(Local::Context->new());

		is_deeply($plugin->json_decode('{"a":[1,{"b":null}]}'), { a => [1, { b => undef }] }, 'a structure');
		is($plugin->json_decode('"x"'), 'x', 'a non-reference value');
		seen('JSON::json_decode: decodes');

		dies_ok { $plugin->json_decode('this is { not JSON') } 'text that is not JSON dies';
		dies_ok { $plugin->json_decode('') } 'an empty string dies';
		seen('JSON::json_decode: dies on non-JSON');
	};
};

# ===========================================================================
# Web::VWF::Mail
# ===========================================================================

# A stand-in for sendmail(1): appends the message and the arguments to files
# in the scratch directory, and exits with the status it is given.
sub fake_sendmail {
	my ($name, $status) = @_;

	my $dir = File::Spec->catdir($SCRATCH, $name);
	make_path($dir);
	my $script = File::Spec->catfile($dir, 'sendmail');
	open(my $fh, '>', $script) or die "$script: $!";
	print $fh "#!/bin/sh\n",
		"cat >> '$dir/stdin'\n",
		"echo \"\$@\" >> '$dir/args'\n",
		"exit $status\n";
	close($fh) or die "$script: $!";
	chmod 0755, $script;

	return ($script, $dir);
}

sub slurp {
	my $file = shift;

	return undef unless(-e $file);
	open(my $fh, '<', $file) or die "$file: $!";
	local $/;
	my $content = <$fh>;
	close($fh);
	return $content;
}

# Run $code and return the warnings it gave
sub warnings_from {
	my $code = shift;

	my @warnings;
	local $SIG{__WARN__} = sub { push @warnings, @_ };
	$code->();
	return @warnings;
}

subtest 'Web::VWF::Mail' => sub {
	my $message = "From: $CFG{from}\nTo: someone\@example.net\nSubject: hello\n\nBody line\n";

	subtest 'new' => sub {
		my $mail = Web::VWF::Mail->new(from => $CFG{from});
		returns_ok($mail, { type => 'object', isa => 'Web::VWF::Mail' }, 'an object from a list');
		isa_ok(Web::VWF::Mail->new({ from => $CFG{from} }), 'Web::VWF::Mail', 'and from a hash reference');

		throws_ok { Web::VWF::Mail->new() } qr/\Afrom is required at /, 'from is required';
		throws_ok { Web::VWF::Mail->new(from => '') } qr/\Afrom is required at /, 'an empty from is missing';
		seen('Mail::new: from is required');

		# Anything sendmail could take for an option or a second header
		foreach my $bad ("-X/etc/passwd", "a\@b.example\nBcc: x\@example.net", "a b\@example.net", "a\@b\x00", "a\@b\x7f", "a\r\@b") {
			(my $shown = $bad) =~ s/([^\x21-\x7e])/sprintf('\\x%02x', ord($1))/ge;
			throws_ok { Web::VWF::Mail->new(from => $bad) } qr/\Afrom is not a valid envelope sender at /,
				"'$shown' is refused";
		}
		seen('Mail::new: from is not a valid envelope sender');
	};

	subtest 'print' => sub {
		my $mail = Web::VWF::Mail->new(from => $CFG{from});

		is($mail->print('a', 'b'), 1, 'returns 1');
		is($mail->print(), 1, 'returns 1 for no arguments');
		returns_is($mail->print('c'), { type => 'integer', min => 1, max => 1 }, 'the integer 1');
		seen('Mail::print: returns 1');

		keeps_dollar_at('print', sub { $mail->print('x') });
		preserves_globals('print', sub { $mail->print('x') });
	};

	subtest 'close: unsigned delivery' => sub {
		my ($script, $dir) = fake_sendmail('unsigned', 0);
		my $mail = Web::VWF::Mail->new(from => $CFG{from}, sendmail => $script);

		# One print per header, as the POD says a caller may
		$mail->print("From: $CFG{from}\n");
		$mail->print("To: someone\@example.net\n", "Subject: hello\n\n", "Body line\n");

		my $status = preserves_globals('close', sub { $mail->close() });
		is($status, 1, 'returns 1 when sendmail exits cleanly');
		returns_is($status, { type => 'integer', min => 0, max => 1 }, 'an integer in 0..1');
		seen('Mail::close: sent unsigned returns 1');

		is(slurp("$dir/stdin"), "From: $CFG{from}\r\nTo: someone\@example.net\r\nSubject: hello\r\n\r\nBody line\r\n",
			'sent with CRLF line endings and no signature');
		is(slurp("$dir/args"), "-t -f $CFG{from}\n", 'sendmail is run with -t and -f from');

		is($mail->close(), 1, 'a second close returns the first result');
		is(slurp("$dir/stdin"), "From: $CFG{from}\r\nTo: someone\@example.net\r\nSubject: hello\r\n\r\nBody line\r\n",
			'and the message is not sent again');
		seen('Mail::close: second call does not resend');

		keeps_dollar_at('close', sub {
			my ($s) = fake_sendmail('unsigned_dollar_at', 0);
			my $m = Web::VWF::Mail->new(from => $CFG{from}, sendmail => $s);
			$m->print($message);
			$m->close();
		});
	};

	subtest 'close: line endings already CRLF are not doubled' => sub {
		my ($script, $dir) = fake_sendmail('crlf', 0);
		my $mail = Web::VWF::Mail->new(from => $CFG{from}, sendmail => $script);
		$mail->print("A: 1\r\nB: 2\nC: 3\r\n");
		$mail->close();
		is(slurp("$dir/stdin"), "A: 1\r\nB: 2\r\nC: 3\r\n", 'mixed endings all become CRLF');
	};

	subtest 'close: failures are 0, never an exception' => sub {
		my $missing = File::Spec->catfile($SCRATCH, 'no-such-dir', 'sendmail');
		my $mail = Web::VWF::Mail->new(from => $CFG{from}, sendmail => $missing);
		$mail->print($message);

		my $status;
		my @warnings = warnings_from(sub { $status = $mail->close() });
		is($status, 0, 'a program that cannot be run is 0');
		is(scalar(@warnings), 1, 'with one warning');
		like($warnings[0], qr/\ACannot run \Q$missing\E: No such file or directory at /,
			'which names the program and the reason');
		seen('Mail::close: Cannot run');

		my @again = warnings_from(sub { $status = $mail->close() });
		is($status, 0, 'a second close repeats the failure');
		is(scalar(@again), 0, 'without trying again');

		my ($script, $dir) = fake_sendmail('failing', 3);
		my $failing = Web::VWF::Mail->new(from => $CFG{from}, sendmail => $script);
		$failing->print($message);
		is($failing->close(), 0, 'sendmail exiting with a failure status is 0');
		ok(defined(slurp("$dir/stdin")), 'after the message was written to it');
		seen('Mail::close: sendmail failure status returns 0');

		is($failing->close(), 0, 'the failure is remembered');
	};

	subtest 'close: signing problems warn and the message still goes out' => sub {
		my $keyfile = File::Spec->catfile($SCRATCH, 'dkim.private');
		open(my $fh, '>', $keyfile) or die "$keyfile: $!";
		print $fh "not a real key\n";
		close($fh) or die "$keyfile: $!";

		my $build = sub {
			my ($name, %args) = @_;
			my ($script, $dir) = fake_sendmail($name, 0);
			my $mail = Web::VWF::Mail->new(from => $CFG{from}, sendmail => $script,
				domain => $CFG{domain}, selector => $CFG{selector}, keyfile => $keyfile, %args);
			$mail->print($message);
			return ($mail, $dir);
		};
		(my $crlf_message = $message) =~ s/\n/\r\n/g;

		# Unset domain, selector or keyfile: signing is skipped silently
		foreach my $missing (qw(domain selector keyfile)) {
			my ($mail, $dir) = $build->("skip_$missing", $missing => undef);
			my @warnings = warnings_from(sub { $mail->close() });
			is_deeply(\@warnings, [], "no $missing: no warning");
			is(slurp("$dir/stdin"), $crlf_message, "no $missing: sent unsigned");
		}

		# A key that cannot be read
		{
			my $unreadable = File::Spec->catfile($SCRATCH, 'missing.private');
			my ($mail, $dir) = $build->('unreadable', keyfile => $unreadable);
			my @warnings = warnings_from(sub { is($mail->close(), 1, 'an unreadable key: still delivered') });
			is_deeply(\@warnings, ["DKIM key $unreadable is not readable; sending unsigned\n"], 'the key is named in the warning');
			is(slurp("$dir/stdin"), $crlf_message, 'and the message is unsigned');
			seen('Mail::close: DKIM key is not readable');
		}

		# Mail::DKIM::Signer cannot be built
		{
			mock 'Mail::DKIM::Signer::new' => sub { die "boom\n" };
			my ($mail, $dir) = $build->('nosigner');
			my @warnings = warnings_from(sub { is($mail->close(), 1, 'no signer: still delivered') });
			is_deeply(\@warnings, ["Cannot create DKIM signer: boom\n; sending unsigned\n"], 'the reason is in the warning');
			is(slurp("$dir/stdin"), $crlf_message, 'and the message is unsigned');
			seen('Mail::close: Cannot create DKIM signer');
			restore_all();
		}

		# A signer that gives no signature, and one that dies on a corrupt key
		{
			mock 'Mail::DKIM::Signer::new' => sub { return Local::Signer->new('empty') };
			my ($mail, $dir) = $build->('nosignature');
			my @warnings = warnings_from(sub { is($mail->close(), 1, 'no signature: still delivered') });
			is_deeply(\@warnings, ["DKIM signing produced no signature; sending unsigned\n"], 'warns that there was none');
			is(slurp("$dir/stdin"), $crlf_message, 'and the message is unsigned');
			seen('Mail::close: DKIM signing produced no signature');

			mock 'Mail::DKIM::Signer::new' => sub { return Local::Signer->new('dies') };
			($mail, $dir) = $build->('corruptkey');
			@warnings = warnings_from(sub { $mail->close() });
			is_deeply(\@warnings, ["DKIM signing produced no signature: corrupt key\n; sending unsigned\n"], 'a die while signing is in the warning');
			is(slurp("$dir/stdin"), $crlf_message, 'and the message is unsigned');
			restore_all();
		}

		# A signer that works: the signature goes in front of the message
		{
			mock 'Mail::DKIM::Signer::new' => sub { return Local::Signer->new('signs') };
			my ($mail, $dir) = $build->('signed');
			my @warnings = warnings_from(sub { is($mail->close(), 1, 'signed: delivered') });
			is_deeply(\@warnings, [], 'signed: no warning');
			is(slurp("$dir/stdin"), "DKIM-Signature: v=1; fake\r\n$crlf_message", 'the signature is the first header line');
			seen('Mail::close: signed returns 1');
			restore_all();
		}

		keeps_dollar_at('close (signing failure)', sub {
			mock 'Mail::DKIM::Signer::new' => sub { die "boom\n" };
			my ($mail) = $build->('nosigner_dollar_at');
			warnings_from(sub { $mail->close() });
			restore_all();
		});
	};

	subtest 'close: a real DKIM signature' => sub {
		plan skip_all => 'Mail::DKIM is not installed' unless($HAVE_REAL_DKIM);
		plan skip_all => 'Crypt::OpenSSL::RSA is not installed' unless(eval { require Crypt::OpenSSL::RSA; 1 });

		my $rsa = Crypt::OpenSSL::RSA->generate_key(2048);
		my $keyfile = File::Spec->catfile($SCRATCH, 'real-dkim.private');
		open(my $fh, '>', $keyfile) or die "$keyfile: $!";
		print $fh $rsa->get_private_key_string();
		close($fh) or die "$keyfile: $!";

		my ($script, $dir) = fake_sendmail('realsigned', 0);
		my $mail = Web::VWF::Mail->new(from => $CFG{from}, sendmail => $script,
			domain => $CFG{domain}, selector => $CFG{selector}, keyfile => $keyfile);
		$mail->print($message);

		my @warnings = warnings_from(sub { is($mail->close(), 1, 'delivered') });
		is_deeply(\@warnings, [], 'no warning');

		my $sent = slurp("$dir/stdin");
		like($sent, qr/\ADKIM-Signature: v=1; a=rsa-sha256; c=relaxed\/relaxed; d=\Q$CFG{domain}\E;[^\r\n]*? s=\Q$CFG{selector}\E;/,
			'a relaxed/relaxed rsa-sha256 signature for the domain and selector comes first');
		unlike($sent, qr/(?<!\r)\n/, 'every line ends in CRLF, signature included');
	};
};

# Stands in for Mail::DKIM::Signer, in the modes the Mail subtest asks for
{
	package Local::Signature;

	sub new { return bless {}, shift }
	sub as_string { return 'DKIM-Signature: v=1; fake' }

	package Local::Signer;

	sub new { my ($class, $mode) = @_; return bless { mode => $mode }, $class }
	sub PRINT { my $self = shift; die "corrupt key\n" if($self->{mode} eq 'dies'); return 1 }
	sub CLOSE { return 1 }
	sub signatures { my $self = shift; return $self->{mode} eq 'signs' ? (Local::Signature->new()) : () }
}

# ===========================================================================
# Web::VWF::Utils
# ===========================================================================
subtest 'Web::VWF::Utils' => sub {
	# The environment each cache test starts from: no override of the cache
	# directory, whatever the developer's shell has set
	my $clean_env = sub {
		delete @ENV{qw(CACHEDIR CACHE_DIR root_dir TEST_MEMORY_CACHE_DRIVER TEST_DISC_CACHE_DRIVER)};
	};

	subtest 'env_cache_dir' => sub {
		local %ENV = %ENV;
		$clean_env->();

		is(env_cache_dir(), undef, 'undef when neither is set');
		$ENV{CACHEDIR} = '';
		$ENV{CACHE_DIR} = '';
		is(env_cache_dir(), undef, 'undef when both are empty');
		seen('Utils::env_cache_dir: undef when unset or empty');

		$ENV{CACHE_DIR} = '/second';
		is(env_cache_dir(), '/second', 'CACHE_DIR when CACHEDIR is empty');
		seen('Utils::env_cache_dir: CACHE_DIR second');

		$ENV{CACHEDIR} = '/first';
		is(env_cache_dir(), '/first', 'CACHEDIR wins over CACHE_DIR');
		seen('Utils::env_cache_dir: CACHEDIR first');

		keeps_dollar_at('env_cache_dir', sub { env_cache_dir() });
	};

	subtest 'ids_threshold' => sub {
		is(ids_threshold({ security => { ids_threshold => 25 } }), 25, 'the configured value');
		is(ids_threshold({ security => { ids_threshold => '12.5' } }), 12.5, 'a decimal one');
		is(ids_threshold({ security => { ids_threshold => 0 } }), 0, 'zero is allowed');
		seen('Utils::ids_threshold: configured value');

		my @invalid = (
			['missing', {}],
			['no config', undef],
			['a string for the config', 'security'],
			['security not a hash', { security => 'x' }],
			['not a number', { security => { ids_threshold => 'high' } }],
			['negative', { security => { ids_threshold => -1 } }],
			['Inf', { security => { ids_threshold => 'Inf' } }],
			['NaN', { security => { ids_threshold => 'NaN' } }],
			['a reference', { security => { ids_threshold => [5] } }],
			['undef', { security => { ids_threshold => undef } }],
		);
		foreach my $case (@invalid) {
			is(ids_threshold($case->[1]), $CFG{default_ids_threshold}, "$case->[0]: the default of 8, not an error");
		}
		is(ids_threshold(), $CFG{default_ids_threshold}, 'called with no argument: the default');
		seen('Utils::ids_threshold: default of 8');

		returns_ok(ids_threshold({}), { type => 'number', min => 0 }, 'a number of zero or more');
		keeps_dollar_at('ids_threshold', sub { ids_threshold({ security => { ids_threshold => 'x' } }) });
	};

	subtest 'redact_config' => sub {
		my $config = {
			site => 'example',
			recaptcha => { site_key => 'public', secret_key => 's3' },
			security => { csrf => { secret => 'topsecret', enabled => 1 } },
			list => [ { password => 'p', name => 'n' }, 'plain' ],
			DB_PASSWD => 'x',
			AuthToken => 'x',
			Credentials => 'x',
			Cookie => 'x',
			Authorization => 'x',
			undefined => undef,
		};
		my $before = JSON::MaybeXS->new(canonical => 1)->encode($config);

		my $copy = preserves_globals('redact_config', sub { redact_config($config) });
		returns_ok($copy, { type => 'hashref' }, 'a hashref');
		is($copy->{site}, 'example', 'an ordinary value is kept');
		is($copy->{recaptcha}{site_key}, $CFG{redacted}, 'a key name containing "key" is masked');
		is($copy->{recaptcha}{secret_key}, $CFG{redacted}, 'a nested secret is masked');
		is($copy->{security}{csrf}{secret}, $CFG{redacted}, 'a deeply nested secret is masked');
		is($copy->{security}{csrf}{enabled}, 1, 'its neighbour is kept');
		is($copy->{list}[0]{password}, $CFG{redacted}, 'a password inside an array is masked');
		is($copy->{list}[0]{name}, 'n', 'its neighbour is kept');
		is($copy->{list}[1], 'plain', 'a plain array element is kept');
		foreach my $name (qw(DB_PASSWD AuthToken Credentials Cookie Authorization)) {
			is($copy->{$name}, $CFG{redacted}, "$name is masked, whatever its case");
		}
		ok(exists $copy->{undefined} && !defined $copy->{undefined}, 'undef is kept');
		seen('Utils::redact_config: secrets masked');

		is(JSON::MaybeXS->new(canonical => 1)->encode($config), $before, 'the original is not changed');
		seen('Utils::redact_config: original untouched');

		isnt(Scalar::Util::blessed($copy) // '', 'Web::VWF::Config', 'the copy is a plain hash');
		my $blessed = redact_config(bless { secret => 'x', ok => 1 }, 'Some::Class');
		is(Scalar::Util::blessed($blessed), undef, 'a blessed hash gives an unblessed copy');
		is_deeply($blessed, { secret => $CFG{redacted}, ok => 1 }, 'with the same content, masked');

		is(redact_config('text'), 'text', 'a string is returned as it is');
		is(redact_config(undef), undef, 'undef is returned as it is');

		# A loop in the configuration must end
		my %loop = (name => 'x');
		$loop{self} = \%loop;
		my $flat = redact_config(\%loop);
		my $node = $flat;
		my $levels = 0;
		while(ref($node) eq 'HASH') {
			$node = $node->{self};
			$levels++;
		}
		is($node, $CFG{too_deep}, 'a self-referencing configuration ends in [TOO DEEP]');
		is($levels, $CFG{max_depth} + 1, 'after the documented depth');
		seen('Utils::redact_config: [TOO DEEP]');

		keeps_dollar_at('redact_config', sub { redact_config($config) });
	};

	subtest 'log_environment' => sub {
		local %ENV = (ZED => 'last', ALPHA => 'first', MY_SECRET => 'hide-me', PLAIN_TOKEN => 'hide-too', EMPTY_ONE => '');
		my $logger = Local::Logger->new();

		my $result = preserves_globals('log_environment', sub { log_environment($logger) });
		is($result, undef, 'returns undef');
		is_deeply([$logger->messages('debug')],
			['ALPHA=first', 'EMPTY_ONE=', "MY_SECRET=$CFG{redacted}", "PLAIN_TOKEN=$CFG{redacted}", 'ZED=last'],
			'one NAME=value line per variable, in name order, secrets hidden');
		is_deeply([map { $_->[0] } @{$logger->{lines}}], [('debug') x 5], 'all at debug level');
		seen('Utils::log_environment: one line per variable');

		keeps_dollar_at('log_environment', sub { log_environment(Local::Logger->new()) });
	};

	subtest 'distance' => sub {
		my $km = Web::VWF::Utils::distance(@CFG{qw(london_lat london_lon paris_lat paris_lon)}, 'K');
		cmp_ok($km, '>', $CFG{london_paris_km_min}, 'London to Paris is more than 340 km');
		cmp_ok($km, '<', $CFG{london_paris_km_max}, 'and less than 348 km');
		returns_ok($km, { type => 'number', min => 0 }, 'a number');
		seen('Utils::distance: kilometres');

		my $miles = Web::VWF::Utils::distance(@CFG{qw(london_lat london_lon paris_lat paris_lon)});
		my $explicit = Web::VWF::Utils::distance(@CFG{qw(london_lat london_lon paris_lat paris_lon)}, 'M');
		is($miles, $explicit, 'the default unit is M');
		is(Web::VWF::Utils::distance(@CFG{qw(london_lat london_lon paris_lat paris_lon)}, undef), $miles, 'undef means M');
		cmp_ok(abs($km / $miles - $CFG{km_per_mile}), '<', 0.01, 'kilometres and miles agree');

		my $nm = Web::VWF::Utils::distance(@CFG{qw(london_lat london_lon paris_lat paris_lon)}, 'N');
		cmp_ok($nm, '<', $miles, 'a nautical mile is longer than a statute one');
		is(Web::VWF::Utils::distance(@CFG{qw(london_lat london_lon paris_lat paris_lon)}, 'k'), $km, 'the unit is case-insensitive');

		my $back = Web::VWF::Utils::distance(@CFG{qw(paris_lat paris_lon london_lat london_lon)}, 'K');
		cmp_ok(abs($km - $back), '<', 1e-9, 'the distance is symmetric');

		my $degree = Web::VWF::Utils::distance(0, 0, 0, 1, 'K');
		cmp_ok(abs($degree - $CFG{km_per_degree_equator}), '<', 0.01, 'one degree of longitude at the equator');

		my $antipodes = Web::VWF::Utils::distance(0, 0, 0, 180, 'K');
		cmp_ok(abs($antipodes - 6371 * 3.14159265358979), '<', 0.01, 'half the circumference at 180 degrees');
		is(ref(\$antipodes), 'SCALAR', 'and a plain number, even with rounding at the antipodes');
		is(ref(\Web::VWF::Utils::distance(90, 0, -90, 0, 'K')), 'SCALAR', 'pole to pole is a plain number too');

		is(Web::VWF::Utils::distance(10, 20, 10, 20, 'K'), 0, 'the same point is 0');
		seen('Utils::distance: identical points are 0');

		throws_ok { Web::VWF::Utils::distance(10, 20, 10, 20, 'X') } qr/\AUnknown unit 'X'\. Use 'K', 'N', or 'M' at /,
			'a bad unit is reported even for identical points';
		throws_ok { Web::VWF::Utils::distance(1, 2, 3, 4, 'KM') } qr/Unknown unit 'KM'/, 'a unit of more than one letter';
		seen('Utils::distance: Unknown unit');

		throws_ok { Web::VWF::Utils::distance(undef, 0, 0, 0) } qr/\Alat1 must be defined at /, 'lat1 must be defined';
		throws_ok { Web::VWF::Utils::distance(0, undef, 0, 0) } qr/\Alon1 must be defined at /, 'lon1 must be defined';
		throws_ok { Web::VWF::Utils::distance(0, 0, undef, 0) } qr/\Alat2 must be defined at /, 'lat2 must be defined';
		throws_ok { Web::VWF::Utils::distance(0, 0, 0, undef) } qr/\Alon2 must be defined at /, 'lon2 must be defined';
		seen('Utils::distance: lat1 must be defined');

		throws_ok { Web::VWF::Utils::distance(0, 0, 0, 'abc') } qr/\Alon2 must be numeric at /, 'lon2 must be numeric';
		throws_ok { Web::VWF::Utils::distance('x', 0, 0, 0) } qr/\Alat1 must be numeric at /, 'lat1 must be numeric';
		throws_ok { Web::VWF::Utils::distance('NaN', 0, 0, 0) } qr/\Alat1 must be numeric at /, 'NaN is not a number here';
		seen('Utils::distance: lon2 must be numeric');

		throws_ok { Web::VWF::Utils::distance(91, 0, 0, 0) } qr/\ALatitude must be between -90 and 90 degrees at /, 'lat1 above 90';
		throws_ok { Web::VWF::Utils::distance(0, 0, -90.5, 0) } qr/\ALatitude must be between -90 and 90 degrees at /, 'lat2 below -90';
		seen('Utils::distance: Latitude must be between -90 and 90 degrees');

		throws_ok { Web::VWF::Utils::distance(0, 180.1, 0, 0) } qr/\ALongitude must be between -180 and 180 degrees at /, 'lon1 above 180';
		throws_ok { Web::VWF::Utils::distance(0, 0, 0, -181) } qr/\ALongitude must be between -180 and 180 degrees at /, 'lon2 below -180';
		seen('Utils::distance: Longitude must be between -180 and 180 degrees');

		lives_ok { Web::VWF::Utils::distance(90, 180, -90, -180) } 'the limits themselves are accepted';

		preserves_globals('distance', sub { Web::VWF::Utils::distance(1, 2, 3, 4) });
		keeps_dollar_at('distance', sub { Web::VWF::Utils::distance(1, 2, 3, 4) });
	};

	subtest 'create_memory_cache and create_disc_cache: success' => sub {
		local %ENV = %ENV;
		$clean_env->();
		my $logger = Local::Logger->new();

		my $cache = create_memory_cache(config => {}, logger => $logger, namespace => 'unit');
		isa_ok($cache, 'CHI::Driver');
		isa_ok($cache, 'CHI::Driver::Memory');
		returns_ok($cache, { type => 'object' }, 'an object');
		is($cache->namespace(), 'unit', 'in the namespace asked for');
		seen('Utils::create_memory_cache: returns CHI object');

		is_deeply([$logger->messages('info')], ['No driver specified for memory_cache, using Memory'],
			'the default driver is logged');
		seen('Utils::create_memory_cache: default driver logged');

		$cache->set(k => 'v');
		is($cache->get('k'), 'v', 'it works');

		my $other = create_memory_cache({ config => { memory_cache => { driver => 'Memory' } } });
		is($other->namespace(), 'default', 'the namespace is "default" when none is given; a hash reference is accepted');

		my $dir = File::Spec->catdir($SCRATCH, 'cachedir', 'nested');
		$ENV{CACHEDIR} = $dir;
		my $disc = create_disc_cache(config => { disc_cache => { driver => 'File' } }, namespace => 'disc');
		isa_ok($disc, 'CHI::Driver::File');
		ok(-d $dir, 'CACHEDIR is created when it does not exist');
		is($disc->root_dir(), $dir, 'and used as the root of a file-based cache');
		seen('Utils::create_disc_cache: File driver in CACHEDIR');

		my $null = create_disc_cache(config => { disc_cache => { driver => 'Null' } });
		isa_ok($null, 'CHI::Driver::Null');

		keeps_dollar_at('create_memory_cache', sub { create_memory_cache(config => {}) });
		preserves_globals('create_memory_cache', sub { create_memory_cache(config => {}) });
	};

	subtest 'create_memory_cache: a driver that is not installed falls back' => sub {
		local %ENV = %ENV;
		$clean_env->();
		plan skip_all => 'CHI::Driver::Memcached is installed' if(CHI::Driver::Memcached->can('new'));

		mock 'Web::VWF::Utils::require_module' => sub { die "Can't locate CHI/Driver/Memcached.pm\n" };
		my $logger = Local::Logger->new();
		my $cache = create_memory_cache(config => { memory_cache => { driver => 'Memcached' } }, logger => $logger);
		isa_ok($cache, 'CHI::Driver::Memory', 'the fallback for a memory cache');
		is_deeply([$logger->messages('warn')], ['CHI driver Memcached not available, falling back to Memory'],
			'the fallback is logged at warn');
		seen('Utils::create_memory_cache: fallback logged');
		restore_all();
	};

	subtest 'create_*_cache: errors' => sub {
		local %ENV = %ENV;
		$clean_env->();
		my $logger = Local::Logger->new();

		throws_ok { create_memory_cache() } qr/config is not optional/, 'config is not optional';
		throws_ok { create_disc_cache(logger => $logger) } qr/config is not optional/, 'nor for the disc cache';
		seen('Utils::create_cache: config is not optional');

		throws_ok { create_memory_cache(config => { memory_cache => 'Memory' }) }
			qr/\ACache configuration must be a hash reference at /, 'a cache setting that is not a hash';
		seen('Utils::create_cache: Cache configuration must be a hash reference');

		throws_ok { create_memory_cache(config => { memory_cache => { driver => 'Bogus' } }) }
			qr/\AInvalid driver 'Bogus'\. Valid drivers: Memory, BerkeleyDB, DBI, Redis, Memcached, SharedMem, File, Null at /,
			'an unknown driver, with the list of valid ones';
		seen('Utils::create_cache: Invalid driver');

		foreach my $param (qw(port shm_size max_size)) {
			foreach my $bad (0, -1, 'abc', "80\n", '', 1.5) {
				throws_ok { create_memory_cache(config => { memory_cache => { driver => 'Memory', $param => $bad } }) }
					qr/\A\Q$param\E must be a positive integer at /,
					"$param of '" . ($bad =~ s/\n/\\n/gr) . "' is refused";
			}
		}
		throws_ok { create_memory_cache(config => { memory_cache => { driver => 'Memory', port => undef } }) }
			qr/\Aport must be a positive integer at /, 'an undefined port is refused';
		seen('Utils::create_cache: port must be a positive integer');

		throws_ok { create_memory_cache(config => { memory_cache => { driver => 'Memory', port => $CFG{port_max} + 1 } }) }
			qr/\APort must be between 1 and 65535 at /, 'a port above 65535';
		lives_ok { create_memory_cache(config => { memory_cache => { driver => 'Memory', port => $CFG{port_max} } }) }
			'65535 itself is allowed';
		seen('Utils::create_cache: Port must be between 1 and 65535');

		throws_ok { create_memory_cache(config => { memory_cache => { driver => 'Memory', global => 1, datastore => {} } }) }
			qr/\AMemory cache cannot have both global and datastore at /, 'global and datastore together';
		seen('Utils::create_cache: cannot have both global and datastore');

		# No directory anywhere: the argument, the configuration and the environment are all empty
		throws_ok { create_disc_cache(config => { disc_cache => { driver => 'File' } }) }
			qr/\AFile-based cache drivers require 'root_dir' parameter at /, 'a file cache with no directory';
		seen('Utils::create_cache: File-based cache drivers require root_dir');

		my $absent = File::Spec->catdir($SCRATCH, 'does-not-exist');
		throws_ok { create_disc_cache(config => { disc_cache => { driver => 'File' } }, root_dir => $absent) }
			qr/\ARoot directory '\Q$absent\E' does not exist or is not writable at /, 'a root_dir that is not there';
		seen('Utils::create_cache: Root directory does not exist or is not writable');

		# $@ is deliberately not checked after a call that throws: setting it is
		# what an exception does.
	};

	subtest 'create_*_cache: drivers that need a server, with CHI itself mocked' => sub {
		local %ENV = %ENV;
		$clean_env->();

		# CHI->new is replaced so that no server or shared memory is needed, and so
		# that what the driver set-up asked of CHI can be read back
		my %seen_args;
		mock 'CHI::new' => sub { my ($class, %args) = @_; %seen_args = %args; return bless {}, 'Local::FakeCache' };
		# The driver modules need not be installed for what is tested here
		mock 'Web::VWF::Utils::require_module' => sub { return 1 };
		no warnings 'once';
		local *CHI::Driver::Redis::new = sub { 1 };
		local *CHI::Driver::DBI::new = sub { 1 };
		local *CHI::Driver::SharedMem::new = sub { 1 };
		local *CHI::Driver::Memcached::new = sub { 1 };

		my $redis = sub { my %c = @_; return create_memory_cache(config => { memory_cache => { driver => 'Redis', %c } }) };

		$redis->(server => 'a.example.com:6379, b.example.com', port => 6380);
		is_deeply($seen_args{servers}, ['a.example.com:6379', 'b.example.com:6380'], 'servers with and without a port');
		is($seen_args{server}, 'a.example.com:6379', 'the first is the primary');

		$redis->(host => 'h.example.com:1');
		is_deeply($seen_args{servers}, ['h.example.com:1'], '"host" is accepted for "server"');

		throws_ok { $redis->(server => 'noport.example.com') } qr/\APort not specified for server 'noport\.example\.com' at /,
			'a server with no port and no default';
		seen('Utils::create_cache: Port not specified');

		throws_ok { $redis->(server => 'bad host:1') } qr/\AInvalid server format: 'bad host:1' \(expected host:port\) at /,
			'a malformed server';
		seen('Utils::create_cache: Invalid server format');

		throws_ok { $redis->(server => 'h.example.com:70000') } qr/\AInvalid port number: 70000 at /, 'a port out of range';
		throws_ok { $redis->(server => 'h.example.com:0') } qr/\AInvalid port number: 0 at /, 'port 0';
		seen('Utils::create_cache: Invalid port number');

		create_memory_cache(config => { memory_cache => { driver => 'Memcached' } });
		is_deeply($seen_args{servers}, ['127.0.0.1:11211'], 'Memcached defaults to the local server');

		throws_ok { create_memory_cache(config => { memory_cache => { driver => 'DBI' } }) }
			qr/\ADBI driver requires 'connect' parameter at /, 'DBI needs a connect string';
		seen('Utils::create_cache: DBI driver requires connect');

		throws_ok { create_memory_cache(config => { memory_cache => { driver => 'SharedMem' } }) }
			qr/\ASharedMem driver requires 'shm_key' parameter at /, 'SharedMem needs a key';
		seen('Utils::create_cache: SharedMem driver requires shm_key');

		create_memory_cache(config => { memory_cache => { driver => 'SharedMem', shm_key => 1234 } });
		is($seen_args{shm_key}, 1234, 'the SharedMem key is passed on');

		# CHI itself failing is reported, logged and thrown
		my $logger = Local::Logger->new();
		mock 'CHI::new' => sub { die "disk full\n" };
		throws_ok { create_memory_cache(config => { memory_cache => { driver => 'Memory' } }, logger => $logger) }
			qr/Failed to create memory_cache cache with driver Memory: disk full/, 'CHI failing';
		like(($logger->messages('error'))[0], qr/\AFailed to create memory_cache cache with driver Memory: disk full/,
			'and the error is logged as well');
		seen('Utils::create_cache: Failed to create');

		restore_all();
	};
};

# ===========================================================================
# Web::VWF::Allow
# ===========================================================================
{
	# The parts of CGI::Info that Allow reads
	package Local::Info;

	sub new { my ($class, %o) = @_; return bless { as_string => 'AS_STRING', params => undef, cookies => {}, %o }, $class }
	sub is_search_engine { return $_[0]->{search_engine} ? 1 : 0 }
	sub baidu { return $_[0]->{baidu} ? 1 : 0 }
	sub params { return $_[0]->{params} }
	sub as_string { return $_[0]->{as_string} }
	sub tmpdir { return $_[0]->{tmpdir} }
	sub get_cookie { my ($self, %a) = @_; return $self->{cookies}{$a{cookie_name}} }
	sub status { my ($self, @v) = @_; $self->{status} = $v[0] if(@v); return $self->{status} }

	# And of CGI::Lingua
	package Local::Lingua;

	sub new { my ($class, $country) = @_; return bless { country => $country }, $class }
	sub country { return $_[0]->{country} }

	# A CHI cache, with a record of what was set and for how long
	package Local::Cache;

	sub new { my ($class, %store) = @_; return bless { store => {%store}, sets => [], removed => [] }, $class }
	sub get { return $_[0]->{store}{$_[1]} }
	sub set { my ($self, $k, $v, $ttl) = @_; push @{$self->{sets}}, [$k, $v, $ttl]; $self->{store}{$k} = $v; return }
	sub remove { my ($self, $k) = @_; push @{$self->{removed}}, $k; delete $self->{store}{$k}; return }

	# CGI::IDS, with the impact the test asks for
	package Local::IDS;

	our $IMPACT = 0;
	our $SEEN;
	sub new { return bless {}, shift }
	sub set_scan_keys { return 1 }
	sub detect_attacks { my ($self, %a) = @_; $SEEN = { %{$a{request}} }; return $IMPACT }
	sub get_attacks { return [] }
}

subtest 'Web::VWF::Allow' => sub {
	# Everything outside the module is replaced: the throttle, the IDS and the
	# download.  The DShield feed holds one address, in the padded form that
	# DShield uses.
	my $THROTTLED = 0;
	my $FEED = '<?xml version="1.0"?><sources><data><ip>192.000.002.099</ip><count>5</count></data></sources>';
	my $FEED_IP = '192.0.2.99';
	my $CACHED_IP = '192.0.2.250';
	my @DOWNLOADS;
	my @AGENTS;
	my $install_mocks = sub {
		mock 'Web::VWF::Throttle::over_limit' => sub { return $THROTTLED };
		mock 'CGI::IDS::new' => sub { return Local::IDS->new() };
		mock 'LWP::Simple::WithCache::get' => sub { push @DOWNLOADS, $_[0]; push @AGENTS, $LWP::Simple::ua->agent(); return $FEED };
	};
	$install_mocks->();

	# Each case needs an address that has not been judged: the verdicts are
	# kept by the module, for the life of the process
	my $next_host = 0;
	my $addr = sub { return '198.51.100.' . ++$next_host };
	my $today = sub { return DateTime->today()->ymd() };
	my $new_cache = sub { return Local::Cache->new($today->() => $CACHED_IP) };

	my @request_env = qw(REMOTE_ADDR HTTP_USER_AGENT REQUEST_METHOD HTTP_REFERER SCRIPT_URI);

	# Call allow() as a request from $ip, and return what happened:
	# the result, the text of any refusal, and the objects it was given
	my $call = sub {
		my ($ip, %o) = @_;

		local %ENV = %ENV;
		delete @ENV{@request_env};
		$ENV{REMOTE_ADDR} = $ip;
		$ENV{$_} = $o{env}{$_} foreach keys %{$o{env} || {}};

		my $info = exists $o{info} ? $o{info} : Local::Info->new(%{$o{info_args} || {}});
		my $logger = exists $o{logger} ? $o{logger} : Local::Logger->new();
		my $cache = exists $o{cache} ? $o{cache} : $new_cache->();
		my %args = (info => $info, logger => $logger, cache => $cache, lingua => $o{lingua}, config => $o{config});
		delete $args{$_} foreach grep { !defined $args{$_} } keys %args;

		local $@;
		my $result = eval { Web::VWF::Allow::allow(%args) };
		my $error = $@;
		my $text = !$error ? undef : (ref($error) && $error->isa('Error::Simple')) ? $error->text() : "NOT AN Error::Simple: $error";
		diag("$ip: result " . ($result // 'undef') . ", error " . ($text // 'none')) if($ENV{TEST_VERBOSE});

		return { result => $result, error => $text, info => $info, logger => $logger, cache => $cache };
	};

	# A request that must be refused with exactly this message, where ADDR
	# stands for the client's address
	my $refused = sub {
		my ($label, $text, %o) = @_;
		my $ip = $o{ip} // $addr->();
		my $got = $call->($ip, %o);
		(my $want = $text) =~ s/ADDR/$ip/g;
		is($got->{error}, $want, "$label: refused with the documented message");
		return $got;
	};

	subtest 'not run as a CGI: always allowed' => sub {
		local %ENV = %ENV;
		delete @ENV{@request_env};
		is(Web::VWF::Allow::allow(info => Local::Info->new()), 1, 'with no REMOTE_ADDR');
		is(Web::VWF::Allow::allow(), 1, 'even with no arguments');
		seen('Allow::allow: 1 when not a CGI');
	};

	subtest 'info not given' => sub {
		my $logger = Local::Logger->new();
		my $got = $call->($addr->(), info => undef, logger => $logger);
		is($got->{result}, 1, 'allowed');
		is_deeply([$logger->messages('warn')], ['Info not given'], 'and logged at warn');
		seen('Allow::allow: 1 and logged when info is not given');

		my @warnings = warnings_from(sub { $got = $call->($addr->(), info => undef, logger => undef) });
		is($got->{result}, 1, 'allowed, with no logger');
		is(scalar(@warnings), 1, 'one warning');
		like($warnings[0], qr/\AInfo not given at /, 'from carp');
		seen('Allow::allow: carp when info is not given and no logger');
	};

	subtest 'a normal request is allowed' => sub {
		my $got = $call->($addr->());
		is($got->{result}, 1, 'allowed');
		is($got->{error}, undef, 'with no exception');
		returns_is($got->{result}, { type => 'integer', min => 1, max => 1 }, 'returns 1');
		seen('Allow::allow: 1 when allowed');

		my $hash = do {
			local %ENV = %ENV;
			$ENV{REMOTE_ADDR} = $addr->();
			Web::VWF::Allow::allow({ info => Local::Info->new(), cache => $new_cache->() });
		};
		is($hash, 1, 'the arguments may be a hash reference');

		# Called directly, with a cache that has nothing in it, so that the download and its eval run
		my $direct = sub {
			local $ENV{REMOTE_ADDR} = $addr->();
			return Web::VWF::Allow::allow(info => Local::Info->new(), cache => Local::Cache->new());
		};
		preserves_globals('allow', $direct);
		keeps_dollar_at('allow', $direct);
	};

	subtest 'verdicts are remembered, then forgotten' => sub {
		my $ip = $addr->();
		my $first = $call->($ip);
		is($first->{result}, 1, 'allowed');

		# What would now be refused is not looked at: the verdict is cached
		my $again = $call->($ip, env => { HTTP_USER_AGENT => 'masscan' });
		is($again->{result}, 1, 'the same address is answered from the cache');
		is_deeply([$again->{logger}->messages('debug')], ["$ip: cached value 1"], 'and says so');
		seen('Allow::allow: cached verdict');

		# After five minutes it is judged again
		local $FAKE_TIME = CORE::time() + 301;
		my $later = $call->($ip, env => { HTTP_USER_AGENT => 'masscan' });
		is($later->{error}, "$ip: Masscan is blacklisted", 'forgotten after five minutes');
		seen('Allow::allow: verdict forgotten after five minutes');
	};

	subtest 'a refusal throws once, then the address gets 0' => sub {
		my $ip = $addr->();
		my $first = $call->($ip, env => { HTTP_USER_AGENT => 'Mozilla/5.0 zgrab/0.x' });
		is($first->{error}, "$ip: zgrab is blacklisted", 'the first request throws');

		my $second = $call->($ip);
		is($second->{error}, undef, 'the next does not throw');
		is($second->{result}, 0, 'it returns false');
		returns_is($second->{result}, { type => 'integer', min => 0, max => 0 }, 'the integer 0');
		seen('Allow::allow: refusal then 0 for five minutes');

		local $FAKE_TIME = CORE::time() + 299;
		is($call->($ip)->{result}, 0, 'still refused just inside five minutes');
	};

	subtest 'blacklisted robots' => sub {
		my %agents = (
			'Barkrowler' => 'Barkrowler',
			'Mozilla/5.0 (compatible; Barkrowler/0.9; +https://babbar.tech/crawler)' => 'Barkrowler',
			'masscan/1.0' => 'Masscan',
			'WBSearchBot' => 'Warebay',
			'Mozilla/5.0 (compatible; MJ12bot/v1.4.8; http://mj12bot.com/)' => 'Majestic',
			'Mozilla/4.0 (compatible; Vagabondo/4.0; webcrawler at wise-guys dot nl; http://webagent.wise-guys.nl/; http://www.wise-guys.nl/)' => 'wise-guys',
			'Mozilla/5.0 zgrab/0.x' => 'zgrab',
			'Mozilla/5.0 (compatible; IODC-Odysseus Survey 21796-100-051215155936-107; +https://iodc.co.uk)' => 'iodc',
			'Mozilla/5.0 (compatible; adscanner/)' => 'adscanner',
			'Mozilla/5.0 (compatible; SemrushBot/6~bl; +http://www.semrush.com/bot.html)' => 'SemrushBot',
			'ZoominfoBot (zoominfobot at zoominfo dot com)' => 'zoominfobot',
		);
		foreach my $agent (sort keys %agents) {
			my $logger = Local::Logger->new();
			$refused->("agent '$agent'", "ADDR: $agents{$agent} is blacklisted", env => { HTTP_USER_AGENT => $agent }, logger => $logger);
			is_deeply([$logger->messages('info')], ["$agents{$agent} blacklisted"], "'$agents{$agent}' is logged at info");
		}
		seen('Allow::allow: blacklisted robot');

		is($call->($addr->(), env => { HTTP_USER_AGENT => 'Mozilla/5.0 (X11; Linux x86_64) Firefox/120.0' })->{result}, 1, 'an ordinary browser is allowed');
		is($call->($addr->(), env => { HTTP_USER_AGENT => '' })->{result}, 1, 'an empty user agent is allowed');

		# The agent is checked before anything else, so before info is looked at
		$refused->('no info', 'ADDR: Masscan is blacklisted', env => { HTTP_USER_AGENT => 'masscan' }, info => undef);
	};

	subtest 'throttling' => sub {
		my $logger = Local::Logger->new();
		my $ip = $addr->();
		$THROTTLED = 1;
		my $got = $call->($ip, logger => $logger);
		is($got->{error}, "$ip has been throttled", 'refused with the documented message');
		is($got->{info}->status(), 429, 'and the status is 429');
		is_deeply([$logger->messages('warn')], ["$ip has been throttled"], 'logged at warn');
		seen('Allow::allow: has been throttled');

		# Remembered for the interval that was overrun, with the 429, not for the five minutes of other refusals
		my $interval = 60;
		my $ip2 = $addr->();
		$call->($ip2, config => { throttle => { interval => $interval } });
		$THROTTLED = 0;
		my $inside = $call->($ip2);
		is($inside->{result}, 0, 'false while the interval lasts');
		is($inside->{info}->status(), 429, 'and the 429 is given again');
		{
			local $FAKE_TIME = CORE::time() + $interval + 1;
			is($call->($ip2)->{result}, 1, 'served again once the interval has passed, well inside five minutes');
		}

		# With no interval configured, the default of Web::VWF::Throttle
		my $ip3 = $addr->();
		$THROTTLED = 1;
		$call->($ip3);
		$THROTTLED = 0;
		{
			local $FAKE_TIME = CORE::time() + $Web::VWF::Throttle::DEFAULT_INTERVAL - 1;
			is($call->($ip3)->{result}, 0, 'the default interval, just inside');
		}
		{
			local $FAKE_TIME = CORE::time() + $Web::VWF::Throttle::DEFAULT_INTERVAL + 1;
			is($call->($ip3)->{result}, 1, 'and just outside');
		}
		seen('Allow::allow: throttled is remembered for the interval, with 429');
	};

	subtest 'blacklisted countries' => sub {
		my $logger = Local::Logger->new();
		my $ip = $addr->();
		my $got = $call->($ip, lingua => Local::Lingua->new('CN'), logger => $logger);
		is($got->{error}, "$ip: blocked connexion from CN", 'refused with the documented message');
		is($got->{info}->status(), 403, 'status 403');
		is_deeply([$logger->messages('warn')], ["$ip blocked connexion from CN"], 'logged at warn');
		seen('Allow::allow: blocked connexion from country');

		is($call->($addr->(), lingua => Local::Lingua->new('GB'))->{result}, 1, 'a country that is not listed is allowed');
		is($call->($addr->(), lingua => Local::Lingua->new(undef))->{result}, 1, 'an unknown country is allowed');

		# The site's own list replaces the built-in one
		my $config = { blacklist_countries => 'FR' };
		$refused->('configured list', 'ADDR: blocked connexion from FR', lingua => Local::Lingua->new('FR'), config => $config);
		is($call->($addr->(), lingua => Local::Lingua->new('CN'), config => $config)->{result}, 1, 'CN is allowed when the site does not list it');
		is($call->($addr->(), lingua => Local::Lingua->new('CN'), config => { blacklist_countries => {} })->{result}, 1, 'an empty list blocks nobody');

		# The exemptions
		is($call->('192.168.1.' . ++$next_host, lingua => Local::Lingua->new('CN'))->{result}, 1, 'the local network has no country');
		is($call->($addr->(), lingua => Local::Lingua->new('CN'), info_args => { baidu => 1 })->{result}, 1, 'Baidu is allowed from China');
		is($call->($addr->(), lingua => undef)->{result}, 1, 'no lingua, no check');
		seen('Allow::allow: country exemptions');
	};

	subtest 'CGI::IDS' => sub {
		my $get = { REQUEST_METHOD => 'GET' };
		my $params = sub { return { q => 'something' } };

		$Local::IDS::IMPACT = 9;
		my $logger = Local::Logger->new();
		my $ip = $addr->();
		my $got = $call->($ip, env => $get, info_args => { params => $params->() }, logger => $logger);
		is($got->{error}, "$ip: IDS blocked connexion for AS_STRING", 'above the default threshold of 8: refused');
		is($got->{info}->status(), 403, 'status 403');
		like(($logger->messages('warn'))[0], qr/\A\Q$ip\E: IDS blocked connexion for AS_STRING impact = 9\z/, 'logged at warn with the impact');
		seen('Allow::allow: IDS blocked connexion');

		$logger = Local::Logger->new();
		$Local::IDS::IMPACT = 8;
		$got = $call->($addr->(), env => $get, info_args => { params => $params->() }, logger => $logger);
		is($got->{result}, 1, 'at the threshold: allowed');
		like(($logger->messages('info'))[0], qr/IDS noticed but allowed connexion for AS_STRING impact = 8\z/, 'noticed, at info');
		is_deeply([$logger->messages('warn')], [], 'and not as a warning');
		seen('Allow::allow: IDS noticed but allowed');

		# security.ids_threshold is the setting that decides
		$Local::IDS::IMPACT = 20;
		is($call->($addr->(), env => $get, info_args => { params => $params->() }, config => { security => { ids_threshold => 25 } })->{result}, 1,
			'a raised threshold lets 20 through');
		$Local::IDS::IMPACT = 3;
		is($call->($addr->(), env => $get, info_args => { params => $params->() }, config => { security => { ids_threshold => 2 } })->{info}->status(), 403,
			'a lowered one refuses 3');

		$Local::IDS::IMPACT = 0;
		$logger = Local::Logger->new();
		$call->($addr->(), env => $get, info_args => { params => $params->() }, logger => $logger);
		is_deeply([$logger->messages('info'), $logger->messages('warn')], [], 'an impact of 0 is not logged');

		# Only a GET, and only with parameters, is scanned
		$Local::IDS::IMPACT = 100;
		is($call->($addr->(), env => { REQUEST_METHOD => 'POST' }, info_args => { params => $params->() })->{result}, 1, 'a POST is not scanned');
		is($call->($addr->(), env => $get, info_args => { params => {} })->{result}, 1, 'a GET with no parameters is not scanned');
		is($call->($addr->(), env => $get, info_args => { params => undef })->{result}, 1, 'nor one with undefined parameters');
		is($call->($addr->())->{result}, 1, 'nor a request with no method');
		seen('Allow::allow: IDS only scans a GET with parameters');

		# Facebook's click identifier is not an attack
		$Local::IDS::IMPACT = 0;
		undef $Local::IDS::SEEN;
		$call->($addr->(), env => $get, info_args => { params => { q => 'x', fbclid => 'abc' } });
		is_deeply($Local::IDS::SEEN, { q => 'x' }, 'fbclid is not given to the scanner');

		# A request for /etc/passwd is refused whatever the score
		$logger = Local::Logger->new();
		$ip = $addr->();
		$got = $call->($ip, env => $get, info_args => { params => { file => '/etc/passwd' } }, logger => $logger);
		is($got->{result}, 0, '/etc/passwd: returns false rather than throwing');
		is($got->{error}, undef, 'with no exception');
		is($got->{info}->status(), 403, 'status 403');
		like(($logger->messages('warn'))[0], qr/\A\Q$ip\E: blocked connexion attempt for \/etc\/passwd from AS_STRING\z/, 'logged at warn');
		is($call->($ip)->{result}, 0, 'and the address is remembered as refused');
		seen('Allow::allow: /etc/passwd returns 0');
		$Local::IDS::IMPACT = 0;
	};

	subtest 'CGI::IDS, the real one' => sub {
		# Nothing mocked for the IDS: ordinary queries pass and a SQL injection does not
		restore_all();
		mock 'Web::VWF::Throttle::over_limit' => sub { return 0 };
		mock 'LWP::Simple::WithCache::get' => sub { return $FEED };
		my %query = (REQUEST_METHOD => 'GET');
		is($call->($addr->(), env => \%query, info_args => { params => { q => "O'Brien's pub, London" } })->{result}, 1, 'an apostrophe is allowed');
		like($call->($addr->(), env => \%query, info_args => { params => { id => "1' UNION SELECT username, password FROM users--" } })->{error},
			qr/\A198\.51\.100\.\d+: IDS blocked connexion for AS_STRING\z/, 'a SQL injection is refused');
		restore_all();
		$install_mocks->();
	};

	subtest 'Referer, and SCRIPT_URI' => sub {
		foreach my $url ('http://keywords-monitoring-your-success.com/try.php?x=1', 'http://www.tcsindustry.com/', 'http://free-video-tool.com/page') {
			$refused->("trawler $url", 'ADDR: Blocked trawler', env => { HTTP_REFERER => $url });
		}
		seen('Allow::allow: Blocked trawler');

		my $evil = '() { :;}; /bin/bash -c "id"';
		(my $shown = $evil) =~ tr/ /+/;
		$refused->('shellshock', "ADDR: Blocked shellshocker for $shown", env => { HTTP_REFERER => $evil });
		seen('Allow::allow: Blocked shellshocker');

		foreach my $good ('https://www.example.com/page?a=b', 'http://example.org/', 'https://www.example.com/a b') {
			is($call->($addr->(), env => { HTTP_REFERER => $good })->{result}, 1, "the Referer $good is allowed");
		}
		is($call->($addr->(), env => { HTTP_REFERER => '' })->{result}, 1, 'an empty Referer is allowed');

		foreach my $path ('shell.php', 'cmd.php') {
			$refused->($path, 'ADDR: Blocked attacker for ADDR', env => { SCRIPT_URI => "http://www.example.com/$path" });
		}
		seen('Allow::allow: Blocked attacker');
		is($call->($addr->(), env => { SCRIPT_URI => 'http://www.example.com/index.php' })->{result}, 1, 'another script is allowed');
		is($call->($addr->(), env => { SCRIPT_URI => 'http://www.example.com/shell.php.html' })->{result}, 1, 'the name must end the URI');
	};

	subtest 'DShield' => sub {
		# A listed address found in the cache, whether the list is padded or not
		my $listed = '192.0.2.77';
		$refused->('cache holds the address', 'Dshield blocked connexion from ADDR', ip => $listed, cache => Local::Cache->new($today->() => $listed));
		my $padded_client = '192.000.002.079';
		$refused->('client address padded', 'Dshield blocked connexion from ADDR', ip => $padded_client, cache => Local::Cache->new($today->() => '192.0.2.79'));
		seen('Allow::allow: Dshield blocked connexion');

		my $logger = Local::Logger->new();
		@DOWNLOADS = ();
		is($call->($addr->(), cache => $new_cache->(), logger => $logger)->{result}, 1, 'an address not on the list is allowed');
		is_deeply(\@DOWNLOADS, [], 'the list came from the cache, with no download');
		seen('Allow::allow: Dshield list from the cache');

		# Neither a cache nor the means to make one
		is($call->($addr->(), cache => undef, config => undef)->{error}, 'Either cache or config must be given', 'no cache, no config');
		seen('Allow::allow: Either cache or config must be given');

		# A configuration makes a memory cache
		my $made = $new_cache->();
		my %made_with;
		mock 'Web::VWF::Utils::create_memory_cache' => sub { %made_with = @_; return $made };
		is($call->($addr->(), cache => undef, config => { x => 1 })->{result}, 1, 'a configuration is enough');
		is($made_with{namespace}, 'Web::VWF::Allow', 'the cache is made for Allow');
		is_deeply($made_with{config}, { x => 1 }, 'from that configuration');
		restore_all();
		$install_mocks->();

		# Nothing cached: it is downloaded, parsed and stored for a day
		my $empty = Local::Cache->new();
		@DOWNLOADS = ();
		my $got = $call->($addr->(), cache => $empty);
		is($got->{result}, 1, 'allowed when not on the downloaded list');
		is_deeply(\@DOWNLOADS, ['https://secure.dshield.org/api/sources/attacks/100/' . $today->()], 'from the DShield URL for today');
		is($AGENTS[-1], "Web-VWF/$Web::VWF::Allow::VERSION", 'asked for with our own user agent, as DShield refuses that of LWP');
		unlike($LWP::Simple::ua->agent(), qr/^Web-VWF/, 'and the shared user agent is put back');
		is_deeply($empty->{sets}, [[$today->(), $FEED_IP, '1 day']], 'stored for one day, unpadded');
		seen('Allow::allow: Dshield list downloaded and cached');

		is($call->($FEED_IP, cache => Local::Cache->new())->{error}, "Dshield blocked connexion from $FEED_IP", 'an address on the downloaded list is refused');

		# A cached entry that holds nothing is thrown away and the list fetched again
		my $blank = Local::Cache->new($today->() => ',');
		@DOWNLOADS = ();
		$logger = Local::Logger->new();
		$call->($addr->(), cache => $blank, logger => $logger);
		is_deeply($blank->{removed}, [$today->()], 'an empty entry is removed');
		is(scalar(@DOWNLOADS), 1, 'and the list is downloaded again');
		is_deeply([grep { /is empty, deleting/ } $logger->messages('info')], ['DShield cache for ' . $today->() . ' is empty, deleting to force reread'], 'which is logged');
		seen('Allow::allow: Dshield empty cache entry is reread');

		# A download that gives nothing, or rubbish, must not take the site down
		my $url = 'https://secure.dshield.org/api/sources/attacks/100/' . $today->();
		$FEED = undef;
		$logger = Local::Logger->new();
		is($call->($addr->(), cache => Local::Cache->new(), logger => $logger)->{result}, 1, 'no download: allowed');
		is_deeply([$logger->messages('warn')], ["Couldn't download $url"], 'logged at warn');
		my @warnings = warnings_from(sub { $call->($addr->(), cache => Local::Cache->new(), logger => undef) });
		like($warnings[0], qr/\ACouldn't download \Q$url\E at /, 'without a logger it is a carp');
		seen("Allow::allow: Couldn't download");

		# XML::PP complains about the rubbish on its own; that is not what is being tested
		$FEED = 'this is <not valid XML';
		{
			open(my $saved, '>&', \*STDERR) or die "dup: $!";
			open(STDERR, '>', File::Spec->devnull()) or die "devnull: $!";
			warnings_from(sub { is($call->($addr->(), cache => Local::Cache->new())->{result}, 1, 'an unparsable feed: allowed') });
			open(STDERR, '>&', $saved) or die "restore: $!";
		}
		$FEED = '<sources><other/></sources>';
		is($call->($addr->(), cache => Local::Cache->new())->{result}, 1, 'a feed of another shape: allowed');

		# An HTML error page sent with a 200, as DShield did once
		$FEED = "<!doctype html>\n<html><head><link rel=\"x\"></head><body>&comma;&nbsp;<br></body></html>";
		$logger = Local::Logger->new();
		my $failed = Local::Cache->new();
		is($call->($addr->(), cache => $failed, logger => $logger)->{result}, 1, 'an HTML page: allowed');
		is_deeply([$logger->messages('warn')], ["DShield sent something other than its feed from $url"], 'one line, logged at warn');
		is_deeply($failed->{sets}, [[$today->() . ' failed', 1, '15 minutes']], 'the failure is remembered for 15 minutes');
		seen('Allow::allow: DShield sent something other than its feed');

		@DOWNLOADS = ();
		is($call->($addr->(), cache => $failed)->{result}, 1, 'the next address is allowed');
		is_deeply(\@DOWNLOADS, [], 'without a download');
		seen('Allow::allow: DShield failure is remembered');

		# A feed that starts well and then breaks gives one message, not one per error
		$FEED = '<?xml version="1.0"?><sources><data><ip>192.0.2.1</ip></data><data></sources>';
		$logger = Local::Logger->new();
		is($call->($addr->(), cache => Local::Cache->new(), logger => $logger)->{result}, 1, 'a broken feed: allowed');
		my @warned = $logger->messages('warn');
		is(scalar(@warned), 1, 'one message');
		like($warned[0], qr/\ACouldn't parse the DShield feed from \Q$url\E: XML::PP: XML Parsing Error: /, 'saying why');
		seen("Allow::allow: Couldn't parse the DShield feed");
		$FEED = '<?xml version="1.0"?><sources><data><ip>192.000.002.099</ip><count>5</count></data></sources>';
	};

	subtest 'the cookie that one scanner sets' => sub {
		my $logger = Local::Logger->new();
		my $got = $call->($addr->(), info_args => { cookies => { mycustomtrackid => 'x' } }, logger => $logger);
		is($got->{error}, 'Blocking possible jqic', 'refused with the documented message');
		is_deeply([$logger->messages('warn')], ['Blocking possible jqic'], 'logged at warn');
		seen('Allow::allow: Blocking possible jqic');
		is($call->($addr->(), info_args => { cookies => { other => 'x' } })->{result}, 1, 'another cookie is fine');
	};

	subtest 'search engines are let off the crawler checks' => sub {
		$THROTTLED = 1;
		$Local::IDS::IMPACT = 100;
		my $env = { REQUEST_METHOD => 'GET', HTTP_REFERER => 'http://www.tcsindustry.com/', SCRIPT_URI => 'http://x.example/shell.php' };
		my %engine = (search_engine => 1, params => { q => 'x' });

		my $got = $call->($addr->(), env => $env, lingua => Local::Lingua->new('CN'), info_args => {%engine, params => { q => 'x' }});
		is($got->{result}, 1, 'not throttled, no country check, no IDS, no Referer or script checks');

		# But the list of attackers and the cookie still apply
		$refused->('search engine on the DShield list', 'Dshield blocked connexion from ADDR', ip => '192.0.2.80', info_args => {%engine},
			cache => Local::Cache->new($today->() => '192.0.2.80'));
		is($call->($addr->(), info_args => { %engine, cookies => { mycustomtrackid => 1 } })->{error}, 'Blocking possible jqic', 'and the cookie');
		seen('Allow::allow: search engines skip the crawler checks');

		# A client that is not a search engine gets all of them
		like($call->($addr->(), info_args => { params => { q => 'x' } })->{error}, qr/has been throttled/, 'an ordinary client is throttled');
		$THROTTLED = 0;
		$Local::IDS::IMPACT = 0;
	};

	restore_all();
};

# ===========================================================================
# Web::VWF::Throttle
# ===========================================================================
subtest 'Web::VWF::Throttle' => sub {
	my $dir = tempdir(DIR => $SCRATCH, CLEANUP => 1);
	my $count = 0;
	my $new_dir = sub { my $d = File::Spec->catdir($dir, 't' . ++$count); make_path($d); return $d };
	my $info = sub { return Local::Info->new(tmpdir => shift) };
	my $limit = sub { return { throttle => { max_items => 2, interval => 60 } } };

	subtest 'over_limit: counting' => sub {
		my $d = $new_dir->();
		my $args = sub { return (config => $limit->(), info => $info->($d), key => shift) };

		my @got = map { Web::VWF::Throttle::over_limit($args->('a')) } 1 .. 3;
		is_deeply(\@got, [0, 0, 1], 'up to max_items are allowed, the next is over');
		returns_is($got[0], { type => 'integer', min => 0, max => 0 }, 'under the limit is the integer 0');
		returns_is($got[2], { type => 'integer', min => 1, max => 1 }, 'over the limit is the integer 1');
		seen('Throttle::over_limit: 0 under the limit');
		seen('Throttle::over_limit: 1 over the limit');

		is(Web::VWF::Throttle::over_limit($args->('b')), 0, 'each key counts on its own');
		ok(-s File::Spec->catfile($d, 'throttle'), 'the store is the file "throttle" in the temporary directory');

		my $d2 = $new_dir->();
		is(Web::VWF::Throttle::over_limit({ config => $limit->(), info => $info->($d2), key => 'a' }), 0, 'a hash reference is accepted');

		my $d3 = $new_dir->();
		preserves_globals('over_limit', sub { Web::VWF::Throttle::over_limit(config => $limit->(), info => $info->($d3), key => 'a') });
		keeps_dollar_at('over_limit', sub { Web::VWF::Throttle::over_limit(config => $limit->(), info => $info->($d3), key => 'a') });
	};

	subtest 'over_limit: the window passes' => sub {
		my $d = $new_dir->();
		local $FAKE_TIME = CORE::time();
		my $over = sub { Web::VWF::Throttle::over_limit(config => $limit->(), info => $info->($d), key => 'a') };

		is_deeply([map { $over->() } 1 .. 3], [0, 0, 1], 'over the limit');
		$FAKE_TIME += 61;
		is($over->(), 0, 'allowed again once the interval has gone by');
		seen('Throttle::over_limit: window expires');
	};

	subtest 'over_limit: settings and defaults' => sub {
		# No throttle settings: the documented defaults of 30 in 90 seconds
		my $d = $new_dir->();
		my $default = sub { Web::VWF::Throttle::over_limit(info => $info->($d), key => 'a') };
		my @got = map { $default->() } 1 .. ($Web::VWF::Throttle::DEFAULT_MAX_ITEMS + 1);
		is(scalar(grep { $_ == 0 } @got), $Web::VWF::Throttle::DEFAULT_MAX_ITEMS, 'the default allows 30');
		is($got[-1], 1, 'and refuses the 31st');
		is($Web::VWF::Throttle::DEFAULT_INTERVAL, 90, 'the default interval is 90 seconds');

		# throttle.file names the store
		my $named = File::Spec->catfile($new_dir->(), 'my-store');
		Web::VWF::Throttle::over_limit(config => { throttle => { file => $named } }, info => $info->($new_dir->()), key => 'a');
		ok(-s $named, 'the file setting is used instead of the temporary directory');
		seen('Throttle::over_limit: settings and defaults');
	};

	subtest 'over_limit: a store that cannot be used lets the request through' => sub {
		my $file = File::Spec->catfile($dir, 'no-such-directory', 'throttle');
		my $logger = Local::Logger->new();

		my $result = Web::VWF::Throttle::over_limit(config => { throttle => { file => $file } }, info => $info->($dir), key => 'a', logger => $logger);
		is($result, 0, 'not over the limit');
		my @errors = $logger->messages('error');
		is(scalar(@errors), 1, 'one error is logged');
		like($errors[0], qr/\ANot throttling: can't use \Q$file\E: /, 'which names the file');
		seen('Throttle::over_limit: Not throttling');

		lives_ok { $result = Web::VWF::Throttle::over_limit(config => { throttle => { file => $file } }, info => $info->($dir), key => 'a') }
			'with no logger it still does not die';
		is($result, 0, 'and still returns 0');
		ok(!-e $file, 'nothing was created');
	};

	subtest 'the backend: _chain_is_usable' => sub {
		my $class = 'Data::Throttler::Backend::VWF';
		my $chain = sub { return bless { @_ }, 'Data::Throttler::BucketChain' };

		ok($class->_chain_is_usable($chain->(max_items => 1, interval => 1)), 'a bucket chain with both parameters');
		seen('Throttle::_chain_is_usable: usable');

		ok(!$class->_chain_is_usable(undef), 'undef');
		ok(!$class->_chain_is_usable({ max_items => 1, interval => 1 }), 'an unblessed hash');
		ok(!$class->_chain_is_usable($chain->()), 'an empty chain');
		ok(!$class->_chain_is_usable($chain->(max_items => 1)), 'no interval');
		ok(!$class->_chain_is_usable($chain->(interval => 1)), 'no max_items');
		ok(!$class->_chain_is_usable(bless({ max_items => 1, interval => 1 }, 'Other::Class')), 'another class');
		seen('Throttle::_chain_is_usable: unusable');
	};

	# A store file opened as Data::Throttler::Backend::YAML::lock() opens it
	my $open_store = sub {
		my ($content) = @_;
		my $file = File::Spec->catfile($new_dir->(), 'store');
		open(my $out, '>', $file) or die "$file: $!";
		print $out $content;
		close($out) or die "$file: $!";
		open(my $fh, '+<', $file) or die "$file: $!";
		return ($file, bless({ db_file => $file, fh => $fh }, 'Data::Throttler::Backend::VWF'));
	};
	my $good = { chain => { max_items => 5, interval => 60, buckets => [] } };

	subtest 'the backend: load' => sub {
		my $absent = File::Spec->catfile($new_dir->(), 'absent');
		my $unlocked = bless { db_file => $absent }, 'Data::Throttler::Backend::VWF';
		mock 'Data::Throttler::Backend::YAML::load' => sub { return { from => 'parent' } };
		is_deeply($unlocked->load(), { from => 'parent' }, 'with no locked handle it is the parent that reads');
		restore_all();
		seen('Throttle::load: no handle falls back to the parent');

		my (undef, $backend) = $open_store->(YAML::Dump($good));
		my $data = $backend->load();
		returns_ok($data, { type => 'hashref' }, 'a hash reference');
		isa_ok($data->{chain}, 'Data::Throttler::BucketChain', 'the chain');
		is($data->{chain}{max_items}, 5, 'with its max_items');
		is($data->{chain}{interval}, 60, 'and its interval');
		seen('Throttle::load: chain restored');

		# Whatever is wrong with the store, what comes back is a hash with no chain, so that it is rebuilt
		my %unusable = (
			garbage => "::: not yaml [\n\t- {",
			list => YAML::Dump([1, 2, 3]),
			string => YAML::Dump('text'),
			empty => '',
			'chain without parameters' => YAML::Dump({ chain => {} }),
			'chain with one parameter' => YAML::Dump({ chain => { max_items => 5 } }),
		);
		foreach my $name (sort keys %unusable) {
			my (undef, $b) = $open_store->($unusable{$name});
			my @warnings = warnings_from(sub { $data = $b->load() });
			is(ref($data), 'HASH', "$name: a hash reference");
			ok(!exists $data->{chain}, "$name: with no chain");
			is_deeply(\@warnings, [], "$name: and no warning");
		}
		seen('Throttle::load: unusable store has no chain');

		# The record separator and $_ belong to the caller
		local $/ = "\n";
		local $_ = 'sentinel';
		my (undef, $b) = $open_store->(YAML::Dump($good));
		$b->load();
		is($/, "\n", 'the input record separator is restored');
		is($_, 'sentinel', 'and $_ is left alone');
	};

	subtest 'the backend: backend_store_ok' => sub {
		my $class = 'Data::Throttler::Backend::VWF';
		my $absent = bless { db_file => File::Spec->catfile($new_dir->(), 'absent') }, $class;
		is($absent->backend_store_ok(), 1, 'a store that does not exist yet is fine');

		my (undef, $backend) = $open_store->(YAML::Dump($good));
		my $ok = $backend->backend_store_ok();
		ok($ok, 'a store with a usable chain');
		returns_ok($ok, { type => 'boolean' }, 'a boolean');
		seen('Throttle::backend_store_ok: true');

		foreach my $bad ("::: not yaml [\n\t- {", YAML::Dump({ chain => {} }), YAML::Dump([1]), YAML::Dump({ nothing => 1 }), '') {
			my (undef, $b) = $open_store->($bad);
			my $result;
			warnings_from(sub { $result = $b->backend_store_ok() });
			ok(!$result, 'an unusable store: false');
		}
		seen('Throttle::backend_store_ok: false');
	};

	subtest 'the backend: save' => sub {
		my $class = 'Data::Throttler::Backend::VWF';

		# Before the lock the store is being created, and the parent writes it
		my $file = File::Spec->catfile($new_dir->(), 'created');
		my $fresh = bless { db_file => $file }, $class;
		$fresh->save({ chain => 'x' });
		is_deeply(YAML::LoadFile($file), { chain => 'x' }, 'with no locked handle, the parent writes a YAML file');
		seen('Throttle::save: no handle falls back to the parent');

		# With the lock held, it is rewritten through that handle; a long store replaced by a short one leaves no tail
		my ($stored, $backend) = $open_store->(YAML::Dump({ long => 'x' x 200 }));
		my $returned = $backend->save({ short => 1 });
		is($returned, 1, 'returns true');
		returns_ok($returned, { type => 'boolean' }, 'a boolean');
		close($backend->{fh});
		is_deeply(YAML::LoadFile($stored), { short => 1 }, 'the file holds the new data, with none of the old');
		seen('Throttle::save: rewritten in place');

		# A handle that cannot be rewound or truncated.  (The third message, "Can't write", cannot be
		# provoked from a test: print() to a buffered handle succeeds until the buffer is flushed.)
		my ($closed_file, $closed) = $open_store->(YAML::Dump($good));
		close($closed->{fh});
		warnings_from(sub { throws_ok { $closed->save({}) } qr/\ACan't rewind \Q$closed_file\E: /, 'a closed handle cannot be rewound' });
		seen('Throttle::save: Cannot rewind');

		my ($ro_file, $ro) = $open_store->(YAML::Dump($good));
		close($ro->{fh});
		open($ro->{fh}, '<', $ro_file) or die "$ro_file: $!";
		throws_ok { $ro->save({}) } qr/\ACan't truncate \Q$ro_file\E: /, 'a read-only handle cannot be truncated';
		seen('Throttle::save: Cannot truncate');
		is_deeply(YAML::LoadFile($ro_file), $good, 'and the store is left as it was');
	};

	subtest 'the backend, through Data::Throttler' => sub {
		# The pieces together: a store made by Data::Throttler is read back, and a damaged one is rebuilt
		my $file = File::Spec->catfile($new_dir->(), 'through');
		my $make = sub {
			return Data::Throttler->new(max_items => 2, interval => 60, backend => 'VWF', backend_options => { db_file => $file });
		};
		my $t = $make->();
		is_deeply([map { $t->try_push(key => 'k') ? 1 : 0 } 1 .. 3], [1, 1, 0], 'the limit holds');
		is($make->()->try_push(key => 'k') ? 1 : 0, 0, 'a second instance on the same store sees the count');

		open(my $fh, '>', $file) or die "$file: $!";
		print $fh "::: damaged [\n";
		close($fh) or die "$file: $!";
		my @warnings = warnings_from(sub { $t = $make->() });
		ok($t->try_push(key => 'k'), 'a damaged store is rebuilt and counting starts again');
		is_deeply(\@warnings, [], 'without a warning');
	};
};

# ---------------------------------------------------------------------------
# The ledger must be empty: anything left is a documented state that no
# subtest above made happen.
# ---------------------------------------------------------------------------
subtest 'every documented message and return state was exercised' => sub {
	if(my @left = sort keys %LEDGER) {
		fail('untested documented condition: ' . $_) foreach @left;
	} else {
		pass('the ledger is empty');
	}
	is_deeply([sort keys %LEDGER], [], 'nothing left over');
};

done_testing();
