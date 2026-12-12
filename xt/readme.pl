#!/usr/bin/env perl
# Regenerates the examples section of README.md from examples/*.pl: each
# example after perltidy (defaults) and after perlier. Fails if other Perl
# in the README is not formatted.
#   perl xt/readme.pl           rewrite README.md
#   perl xt/readme.pl --check   exit 1 if README.md is out of date
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/../blib/arch";
use IPC::Run3 qw(run3);
use Perlier;

my $root = "$FindBin::RealBin/..";
my $readme = "$root/README.md";
my $check = @ARGV && $ARGV[0] eq '--check';

my $perlier = Perlier->new(verify => 0);
my $text = slurp($readme);
my ($start, $end) = ('<!-- comparison:start -->', '<!-- comparison:end -->');
die "README.md lacks the $start/$end markers\n"
  if $text !~ /\Q$start\E.*\Q$end\E/s;

my $section = "$start\n" . comparison() . "$end";
(my $new = $text) =~ s/\Q$start\E.*\Q$end\E/$section/s;

# The README's own Perl must be what perlier makes of it
(my $prose = $text) =~ s/\Q$start\E.*\Q$end\E//s;
for my $code ($prose =~ /^```perl\n(.*?)^```/msg) {
  my ($formatted) = $perlier->format_text($code);
  die "README.md has Perl that perlier formats differently:\n$code"
    if $formatted ne $code;
}

if ($check) {
  say $new eq $text
    ? 'README.md is up to date'
    : 'README.md is out of date: run perl xt/readme.pl';
  exit($new eq $text ? 0 : 1);
}
open my $fh, '>:raw', $readme or die "$readme: $!";
print {$fh} $new;

# Per example: its title, then perltidy (defaults) and perlier one above
# the other: side by side, two 60-column code blocks overflow GitHub's
# 838 pixels
sub comparison () {
  my $out = '';
  for my $file (sort glob "$root/examples/*.pl") {
    my $src = slurp($file);
    my ($title) = $src =~ /^#: (.*)$/m;
    $src =~ s/^#:.*\n//mg;
    my $tidy = run(['perltidy', '-npro', '-st', '-se'], $src);
    my ($formatted) = $perlier->format_text($src);
    $out .=
      "### $title\n\n" .
      block('perltidy', $tidy) .
      block('perlier', $formatted);
  }
  return $out;
}

sub block ($label, $code) {
  $code =~ s/\n*\z/\n/;
  return "$label:\n\n```perl\n$code```\n\n";
}

sub run ($cmd, $in) {
  run3 $cmd, \$in, \my $out, \my $err;
  die "@$cmd: $err" if $?;
  return $out;
}

sub slurp ($file) {
  open my $fh, '<:raw', $file or die "$file: $!";
  local $/;
  return <$fh>;
}
