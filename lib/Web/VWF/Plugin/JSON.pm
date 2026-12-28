package Web::VWF::Plugin::JSON;

# The JSON plugin for Template Toolkit: [% USE JSON %] then [% JSON.json(value) %],
# and a .json virtual method on hashes, lists and scalars.
#
# This replaces Template::Plugin::JSON, which does the same but is written with
# Moose.  Moose is a large dependency that is hard to build, and it failed to
# configure on Windows, which stopped every Windows job in CI before the first test.
# Nothing here needs more than Template::Plugin and JSON::MaybeXS, and a site's
# templates are unchanged: Web::VWF::Display maps the plugin name JSON to this
# module.

use strict;
use warnings;
use autodie qw(:all);

use JSON::MaybeXS ();
use Scalar::Util qw(weaken);
use Template::Plugin;

our @ISA = ('Template::Plugin');

use version; our $VERSION = version->declare('0.006.2');

=encoding utf8

=head1 NAME

Web::VWF::Plugin::JSON - Encode and decode JSON in a Template Toolkit template

=head1 VERSION

Version 0.006.2

=head1 SYNOPSIS

	[% USE JSON %]
	<script type="application/ld+json">[% JSON.json(schema_org) %]</script>

	[% USE JSON(pretty => 1, canonical => 1) %]
	[% data.json %]

=head1 DESCRIPTION

A drop-in for L<Template::Plugin::JSON> that does not need Moose.  The template
engine in L<Web::VWF::Display> loads it under the name C<JSON>.

The options given to C<USE> are the names of L<JSON::PP> methods (C<pretty>,
C<canonical>, C<utf8>, ...) with the value to call them with; a name that the
encoder does not have is ignored, as in Template::Plugin::JSON.  Values that are
not a reference are encoded too (C<allow_nonref> is always on).

=head1 METHODS

=head2 new

Called by Template Toolkit for C<USE JSON>.  It also defines a C<json> virtual
method for hashes, lists and scalars, which is the same as calling C<json> with
that value.

=head3 API SPECIFICATION

=head4 INPUT

	{
		context => { type => 'object', can => 'define_vmethod' },
		options => { type => 'hashref', optional => 1 },	# JSON::PP method name => value
	}

=head4 OUTPUT

	{ type => 'object', isa => 'Web::VWF::Plugin::JSON' }

=head3 SIDE EFFECTS

Defines C<json> on the context for C<hash>, C<list> and C<scalar>.  Any
argument after the options, and an options argument that is not a hash
reference, is ignored; so is an option the encoder has no method for.

=head3 FORMAL SPECIFICATION

	New
	  ctx? : CONTEXT ; opts? : NAME ⇸ VALUE
	  ───────────
	  vmethods'(hash) ∋ json ∧ vmethods'(list) ∋ json ∧ vmethods'(scalar) ∋ json

=cut

sub new
{
	my ($class, $context, @args) = @_;

	# A single plain argument was an old form that is not supported; it is
	# ignored rather than taken for a hash of options
	my $options = (ref($args[0]) eq 'HASH') ? $args[0] : {};

	my $json = JSON::MaybeXS->new(allow_nonref => 1);
	foreach my $method (sort keys %{$options}) {
		if($json->can($method)) {
			$json->$method($options->{$method});
		}
	}

	my $self = bless { _converter => $json }, $class;

	# The context owns the virtual methods that call back into this object, so
	# the object holds the context weakly, as the original did
	$self->{_context} = $context;
	weaken($self->{_context});

	foreach my $type (qw(hash list scalar)) {
		$context->define_vmethod($type => json => sub { return $self->json(@_) });
	}

	return $self;
}

=head2 json

	[% JSON.json(value) %]

The JSON text for C<value>.

=head3 API SPECIFICATION

=head4 INPUT

	{ value => { type => 'any' } }

=head4 OUTPUT

	{ type => 'string' }

=head3 SIDE EFFECTS

None.  C<undef> is C<null>, and a value that is not a reference is encoded too.

=head3 FORMAL SPECIFICATION

	Json
	  ΞPlugin ; v? : VALUE ; r! : STRING
	  ───────────
	  decode(r!) = v?

=cut

sub json
{
	my ($self, $value) = @_;

	return $self->{_converter}->encode($value);
}

=head2 json_decode

	[% data = JSON.json_decode(text) %]

The Perl data that the JSON text C<text> stands for.  It dies if the text is not
JSON.

=head3 API SPECIFICATION

=head4 INPUT

	{ text => { type => 'string' } }

=head4 OUTPUT

	{ type => 'any' }	# the data structure or value

=head3 SIDE EFFECTS

None.  The message of the exception is that of L<JSON::MaybeXS>.

=head3 FORMAL SPECIFICATION

	JsonDecode
	  ΞPlugin ; t? : STRING ; r! : VALUE
	  ───────────
	  t? ∈ JSON ∧ encode(r!) = t?   (otherwise the operation raises an exception)

=cut

sub json_decode
{
	my ($self, $value) = @_;

	return $self->{_converter}->decode($value);
}

1;

=head1 LIMITATIONS

=over 4

=item *

An option name is accepted when the encoder has a method of that name, and that
method is called with the value, so C<USE JSON(decode =E<gt> 1)> runs C<decode>
and throws the result away instead of being ignored.  Template Toolkit authors
are trusted, and the CPAN plugin behaves the same, so there is no list of allowed
names to keep in step with L<JSON::PP>.

=item *

The options are applied once, by C<USE>.  There is no per-call override, so a
template that wants both compact and pretty output needs two C<USE> lines with
different names: C<USE compact = JSON; USE pretty = JSON(pretty =E<gt> 1)>.

=back

=head1 SEE ALSO

L<Template::Plugin::JSON>, L<Web::VWF::Display>

=head1 AUTHOR

Nigel Horne, C<< <njh at nigelhorne.com> >>

=head1 LICENCE AND COPYRIGHT

Copyright 2010-2026 Nigel Horne.

Usage is subject to the GPL2 licence terms.
If you use it,
please let me know.

=cut
