#!/usr/bin/env perl

# The page script's logger is configured before the first request has a domain.
# It must not read the configuration file named for the server's host name (for
# example vps38148), which would override the site's From address and DKIM
# domain.  Once the first request names the site's domain, the logger must use
# that domain's configuration.

use strict;
use warnings;

use Test::Most;

use File::Copy::Recursive ();
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use FindBin qw($Bin);
use Sys::Hostname qw(hostname);

my $root = File::Spec->catdir($Bin, File::Spec->updir());
my $dir = tempdir(CLEANUP => 1);
my $site = File::Spec->catdir($dir, 'site');
my $share = File::Spec->catdir($dir, 'conf');
my $home = File::Spec->catdir($dir, 'home');
make_path($share, $home);

File::Copy::Recursive::dircopy(File::Spec->catdir($root, 'example'), $site)
	or plan skip_all => "Cannot copy the example site: $!";

my $hostname = hostname();
my $bootstrap_log = File::Spec->catfile($dir, 'bootstrap.log');
my $request_log = File::Spec->catfile($dir, 'request.log');
my $wrong_log = File::Spec->catfile($dir, 'wrong.log');
my $response = File::Spec->catfile($dir, 'response.out');
my $marker = File::Spec->catfile($dir, 'marker.txt');

sub write_config
{
	my ($path, $name, $log) = @_;

	open(my $out, '>', $path) or die "$path: $!";
	print $out qq{<?xml version="1.0"?>\n<config>\n};
	print $out "\t<logger>\n\t\t<file>$log</file>\n\t\t<level>debug</level>\n";
	print $out "\t\t<sendmail>\n\t\t\t<to>alerts\@example.com</to>\n";
	print $out "\t\t\t<from>webmaster\@$name</from>\n\t\t\t<level>fatal</level>\n";
	print $out "\t\t\t<dkim><domain>$name</domain><selector>202611</selector><keyfile>$dir/key.pem</keyfile></dkim>\n";
	print $out "\t\t</sendmail>\n\t</logger>\n</config>\n";
	close($out);
	return;
}

# The site's own log before the domain is known.
write_config(File::Spec->catfile($site, 'conf', 'page.fcgi.conf'), 'site.example', $bootstrap_log);
# The domain's configuration, used once a request names example.com.
write_config(File::Spec->catfile($site, 'conf', 'example.com'), 'example.com', $request_log);
# The server hostname's configuration must never be read by the page script.
write_config(File::Spec->catfile($share, $hostname), 'wrong.example', $wrong_log);

my $driver = File::Spec->catfile($dir, 'driver.pl');
open(my $script, '>', $driver) or die "$driver: $!";
print $script <<'EOF';
use strict;
use warnings;

use Log::WarnDie;
use Web::VWF;

my ($site, $response, $marker) = @ARGV;

sub selected
{
	my $logger = Log::WarnDie->dispatcher();
	my $hash = $logger->{'logger'};
	my $sendmail = (ref($hash) eq 'HASH') ? $hash->{'sendmail'} : {};
	return join("\t",
		($sendmail->{'from'} // ''),
		($sendmail->{'dkim'} ? $sendmail->{'dkim'}->{'domain'} // '' : ''),
		((ref($hash) eq 'HASH') ? $hash->{'file'} // '' : ''));
}

sub record
{
	my ($stage) = @_;

	open(my $out, '>>', $marker) or die "$marker: $!";
	print $out $stage, "\t", selected(), "\n";
	close($out);
	return;
}

my $vwf = Web::VWF->new({ directory => "$site/conf" });
$vwf->_init();
record('bootstrap');
warn "bootstrap probe\n";

# The first request names the site's domain.
$ENV{'HTTP_HOST'} = 'example.com';
$ENV{'REQUEST_METHOD'} = 'GET';
$ENV{'QUERY_STRING'} = 'page=index';
$ENV{'REQUEST_URI'} = '/cgi-bin/page.fcgi?page=index';
$ENV{'SCRIPT_NAME'} = '/cgi-bin/page.fcgi';
$ENV{'SCRIPT_FILENAME'} = "$site/cgi-bin/page.fcgi";
$ENV{'SERVER_PROTOCOL'} = 'HTTP/1.1';
$ENV{'REMOTE_ADDR'} = '127.0.0.1';
$ENV{'HTTP_USER_AGENT'} = 'Mozilla/5.0';
$ENV{'LANG'} = 'en_GB.UTF-8';

open(my $out, '>', $response) or die "$response: $!";
my $saved_stdout = select($out);
$vwf->_doit(debug => 0);
select($saved_stdout);
close($out);
record('request');
warn "request probe\n";
EOF
close($script);

my $lib = File::Spec->catdir($root, 'lib');
{
	local %ENV = (
		PATH => $ENV{'PATH'},
		HOME => $home,
		LANG => 'en_GB.UTF-8',
		SCRIPT_NAME => '/cgi-bin/page.fcgi',
		SCRIPT_FILENAME => File::Spec->catfile($site, 'cgi-bin', 'page.fcgi'),
		root_dir => $site,
		NO_CACHE => 1,
		PERL5LIB => $ENV{'PERL5LIB'},
	);
	my $pid = open(my $fh, '-|', $^X, "-I$lib", $driver, $site, $response, $marker);
	die "Cannot run $driver: $!" unless $pid;
	my $output = do { local $/; <$fh> };
	close($fh);
}

sub read_text
{
	my ($path) = @_;

	open(my $fh, '<', $path) or return '';
	local $/;
	my $text = <$fh>;
	close($fh);
	return $text;
}

my %selected;
foreach my $line (split(/\n/, read_text($marker))) {
	my ($stage, $from, $dkim, $file) = split(/\t/, $line, 4);
	$selected{$stage} = { from => $from, dkim => $dkim, file => $file };
}

is($selected{'bootstrap'}{'from'}, 'webmaster@site.example', 'before the first request the site From address is used');
is($selected{'bootstrap'}{'dkim'}, 'site.example', 'before the first request the site DKIM domain is used');
is($selected{'bootstrap'}{'file'}, $bootstrap_log, 'before the first request the site log is used');
is($selected{'request'}{'from'}, 'webmaster@example.com', 'after the first request the domain From address is used');
is($selected{'request'}{'dkim'}, 'example.com', 'after the first request the domain DKIM domain is used');
is($selected{'request'}{'file'}, $request_log, 'after the first request the domain log is used');

like(read_text($bootstrap_log), qr/bootstrap probe/, 'the bootstrap warning is in the site log');
like(read_text($request_log), qr/request probe/, 'the request warning is in the domain log');
unlike(read_text($bootstrap_log), qr/request probe/, 'the site log is no longer used after the domain is known');
ok(!-e $wrong_log, 'the server hostname configuration is not loaded');

done_testing();
