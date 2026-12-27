# Generated from Makefile.PL using makefilepl2cpanfile

requires 'perl', '5.26.0';

requires 'CGI::ACL', '0.06';   # For deny_cloud
requires 'CGI::Carp';
requires 'CGI::IDS';   # Intrusion detection, used by Allow.pm and Display.pm
requires 'CGI::Info', '1.14';   # 1.14 for is_ai()
requires 'CGI::Lingua', '0.61';
requires 'CHI';
requires 'Carp';
requires 'Carp::Always';
requires 'Class::Simple';
requires 'Config::Abstraction';
requires 'Config::Auto';   # Display/table.pm
requires 'Crypt::URandom';   # CSPRNG for CSRF tokens
requires 'DBD::CSV';
requires 'DBI';
requires 'Data::Dumper';
requires 'Data::Throttler';
requires 'Data::Validate::URI';   # Allow.pm and Display.pm, to check Referer URLs
requires 'Database::Abstraction', '0.58';   # 0.57 and earlier: the meta_data page dies on its second request (t/example-site.t)
requires 'DateTime';   # Allow.pm, for the DShield feed date
requires 'Digest::MD5';
requires 'Digest::SHA';
requires 'Error';
requires 'Error::Simple';
requires 'Exporter';
requires 'FCGI';
requires 'FCGI::Buffer';
requires 'Fcntl';
requires 'File::Basename';
requires 'File::Path';
requires 'File::Slurp';   # Display/table.pm
requires 'File::Spec';
requires 'File::pfopen';
requires 'HTML::D3', '0.30';   # Display/meta_data.pm; 0.23 and earlier take positional arguments, not the hashes it passes
requires 'HTML::SocialMedia';
requires 'HTTP::Date';   # For the Last-Modified header
requires 'HTTP::Status';
requires 'IPC::System::Simple';   # For `use autodie qw(:all)`
requires 'JSON::MaybeXS';
requires 'LWP::Protocol::https';   # For the https URLs of reCAPTCHA and DShield
requires 'LWP::Simple::WithCache';   # Allow.pm, the DShield feed
requires 'LWP::UserAgent';
requires 'List::Util', '1.26';   # For sum0()
requires 'Locale::Object';   # Utils.pm loads Locale::Object::DB itself on Windows (CGI::Lingua needs it anyway)
requires 'Log::Abstraction', '0.44';   # 0.44 for logger.sendmail.dkim
requires 'Log::WarnDie', '0.09';
requires 'Math::Trig';
requires 'Module::Runtime';   # Safe dynamic loading; avoids string eval
requires 'Object::Configure', '0.27';
requires 'POSIX';
requires 'Params::Get', '0.13';
requires 'Params::Validate::Strict';
requires 'Readonly';
requires 'Scalar::Util';
requires 'Sys::MemInfo';
requires 'Sys::Syslog';
requires 'System::Info';
requires 'Template';   # The rendering engine behind the .tmpl files
requires 'Template::Filters';
requires 'Template::Plugin::EnvHash';   # For templates that USE it
requires 'Template::Plugin::Math';
requires 'Text::xSV::Slurp';
requires 'Time::Duration::Parse';   # VWF.pm, rate-limit durations such as '5 minutes'
requires 'Time::HiRes';
requires 'Time::Piece';
requires 'Time::Seconds';
requires 'Timer::Simple';
requires 'Try::Tiny';
requires 'XML::PP';   # Allow.pm, parses the DShield feed; pure Perl, unlike XML::LibXML, which does not build on Windows
requires 'YAML';   # Throttle.pm, Allow.pm and Display.pm
requires 'autodie';
requires 'base';
requires 'constant';
requires 'parent';
requires 'version', '0.77';
recommends 'CGI::Alert';
recommends 'Filesys::Df';
recommends 'Mail::DKIM';
recommends 'XML::SAX';
recommends 'XML::Simple';

on 'configure' => sub {
	requires 'ExtUtils::MakeMaker', '6.64';   # Minimum version for TEST_REQUIRES
};

on 'test' => sub {
	requires 'Cwd';
	requires 'File::Copy';
	requires 'File::Copy::Recursive';   # t/example-site.t, to run the example from a copy
	requires 'File::Temp';
	requires 'FindBin';
	requires 'HTTP::Response';
	requires 'Test::DescribeMe';
	requires 'Test::Memory::Cycle';
	requires 'Test::Mockingbird';
	requires 'Test::Most';
	requires 'Test::Needs';   # t/pod.t, t/pod-coverage.t
	requires 'Test::Returns';
	requires 'Time::Local';
	recommends 'App::Test::Generator', '0.46';
	recommends 'Crypt::OpenSSL::RSA';
	recommends 'IPC::Run3';
	recommends 'Mail::DKIM';
	recommends 'Test::Which';
	recommends 'YAML::XS';
};

on 'develop' => sub {
	requires 'Devel::Cover';
	requires 'Perl::Critic';
	requires 'Pod::Coverage', '0.18';
	requires 'Test::Pod', '1.22';
	requires 'Test::Pod::Coverage', '1.08';   # What t/pod-coverage.t asks for
};
