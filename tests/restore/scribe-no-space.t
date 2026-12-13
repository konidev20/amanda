#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;

my $root = shift or die "Usage: perl $0 PATH_TO_AMANDA_TREE\n";
my $path = "$root/perl/Amanda/Taper/Scribe.pm";
open my $fh, '<', $path or die "$path: $!";
my $source = do { local $/; <$fh> };
my ($method) = $source =~ /^(sub _xmsg_no_space\b.*?^\})/ms;
defined $method or die "Cannot locate _xmsg_no_space in $path";

# Compile the actual method in isolation. The non-global changer branch
# only needs step registration and the transfer element's completion callback.
our $DEVICE_STATUS_SUCCESS = 0;
my %steps;
sub define_steps { return \%steps }
sub step { my ($name, $code) = @_; $steps{$name} = $code }
{
    package RecordingElement;
    sub new_space_available { my ($self, $space) = @_; push @$self, $space }
}

my $compiled = eval "$method\n1;";
ok($compiled, "_xmsg_no_space compiles with Perl $^V") or do {
    diag($@);
    done_testing();
    exit 1;
};
my $element = bless [], 'RecordingElement';
my $scribe = { taperscan => { storage => { erase_on_full => 1 }, chg => { global_space => 0 } } };
_xmsg_no_space($scribe, undef, { elt => $element }, undef);
ok(exists $steps{init}, 'registered the init step') or BAIL_OUT('missing init step');
$steps{init}->();
is_deeply($element, [0], 'emitted one no-space callback with zero available');
done_testing();
