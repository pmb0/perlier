#!/usr/bin/env perl
# Debug aid: shows why a file is refused (deparse diff, or the second pass).
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/../blib/arch";
use Perlier;
use Perlier::Verify;
use File::Temp;

my ($file, @inc) = @ARGV;
@inc = ("$FindBin::RealBin/../corpus") if !@inc;
my $p = Perlier->new(inc => \@inc);
my $bytes = do {
  open my $fh, '<:raw', $file or die;
  local $/;
  <$fh>;
};
my $res = $p->format_source($bytes);
say $res->status, ': ', $res->reason // '';
my $v = Perlier::Verify->new(inc => \@inc);
my ($a, $b);
if (($res->reason // '') eq 'not idempotent') {
  ($a, $b) = ($res->output, Encode::encode('UTF-8', $res->second));
} else {
  ($a, $b) = map {
    my $dep = $v->deparse($_);
    $dep->{text} // $dep->{error} // "compiling stopped early\n";
  } $bytes, $res->output;
}
my ($fa, $fb) = (File::Temp->new, File::Temp->new);
print $fa $a;
print $fb $b;
close $fa;
close $fb;
system 'diff', '-u', $fa->filename, $fb->filename;
