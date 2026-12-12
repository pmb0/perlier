use v5.26;
use warnings;
use feature qw(signatures);
use Test2::V0;
no warnings qw(experimental::signatures); # Test2::V0 turns all warnings on

use Cwd ();
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use IPC::Run3 qw(run3);
use Perlier ();

my $dir = tempdir(CLEANUP => 1);
for my $f (qw(lib/A.pm lib/B/C.pm t/a.t bin/run.pl app.psgi README.md .git/hook.pl blib/lib/A.pm local/lib/X.pm)) {
  make_path($dir . '/' . ($f =~ s{/?[^/]+\z}{}r));
  open my $fh, '>', "$dir/$f" or die;
  print {$fh} "my \$x=1;\n";
}

run3 [$^X, 'script/perlier', '-c', $dir], undef, \my $out, \my $err;
is(
  [$out, [split /\n/, $err], $? >> 8],
  [
    "Checking formatting...\n",
    [
      (
        map {
          "[warn] $dir/$_"
        } qw(app.psgi bin/run.pl lib/A.pm lib/B/C.pm t/a.t)
      ),
      '[warn] Code style issues found in 5 files. Run perlier --write to fix.',
    ],
    1,
  ],
  'a directory stands for its Perl files, without hidden directories and build output',
);

run3 [$^X, 'script/perlier', '--write', "$dir/lib"], undef, \$out, \$err;
run3 [$^X, 'script/perlier', '-w', "$dir/lib/A.pm"], undef, \my $again;
run3 [$^X, 'script/perlier', '-c', "$dir/lib"], undef, \my $checked;
is(
  [$out, $again, $checked],
  [
    "$dir/lib/A.pm\n$dir/lib/B/C.pm\n",
    "$dir/lib/A.pm (unchanged)\n",
    "Checking formatting...\nAll matched files use perlier code style!\n",
  ],
);

{
  # .gitignore and .perlierignore of the working directory
  open my $fh, '>', "$dir/.perlierignore" or die;
  print {$fh} "/lib/B/\n";
  open $fh, '>', "$dir/.gitignore" or die;
  print {$fh} "*.psgi\n";
  my $script = File::Spec->rel2abs('script/perlier');
  my $cwd = Cwd::getcwd();
  chdir $dir or die;
  run3 [$^X, $script, '--check', '.', 'lib/B/C.pm'], undef, \my $out, \my $err;
  run3 [$^X, $script, '--check', '--ignore-path', '.perlierignore', 'app.psgi'],
    undef,
    \my $only_git,
    \my $err2;
  chdir $cwd or die;
  is(
    [$err, $err2],
    [
      "[warn] ./bin/run.pl\n[warn] ./t/a.t\n" .
        "[warn] Code style issues found in 2 files. Run perlier --write to fix.\n",
      "[warn] app.psgi\n" .
        "[warn] Code style issues found in the above file. Run perlier --write to fix.\n",
    ],
    'ignored files are skipped, also when named',
  );
}

run3 [$^X, 'script/perlier', '-l', "$dir/t", "$dir/lib/A.pm"],
  undef,
  \my $listed,
  \my $quiet;
is(
  [$listed, $quiet, $? >> 8],
  ["$dir/t/a.t\n", '', 1],
  '--list-different: only the names of files not formatted',
);

{
  # As an editor calls it: configuration and ignore files of the path
  open my $fh, '>', "$dir/bin/.perlierrc" or die;
  print {$fh} "tabWidth: 4\n";
  my $script = File::Spec->rel2abs('script/perlier');
  my $cwd = Cwd::getcwd();
  chdir $dir or die;
  my $code = "sub f {\nmy \$x=1;\n}\n";
  run3 [$^X, $script, '--stdin-filepath', 'bin/new.pl'], \$code, \my $out;
  my $status = $? >> 8;
  run3 [$^X, $script, '--stdin-filepath', 'lib/B/new.pm'], \$code, \my $kept;
  chdir $cwd or die;
  is(
    [$out, $status, $kept],
    ["sub f {\n    my \$x = 1;\n}\n", 0, $code],
    '--stdin-filepath: as if the code were that file; an ignored one stays',
  );
}

{
  # --write keeps a file's permissions, and a symbolic link: in a directory
  # it is skipped, named it changes the file it points to
  my $d = tempdir(CLEANUP => 1);
  make_path("$d/lib", "$d/elsewhere");
  for my $f ('bin.pl', 'elsewhere/T.pm') {
    open my $fh, '>', "$d/$f" or die;
    print {$fh} "my \$x=1;\n";
  }
  chmod 0755, "$d/bin.pl" or die;
  symlink '../elsewhere/T.pm', "$d/lib/T.pm" or die;
  run3 [$^X, 'script/perlier', '-w', "$d/lib"], undef, \my $in_dir;
  my $kept = -l "$d/lib/T.pm" && slurp("$d/elsewhere/T.pm");
  run3 [$^X, 'script/perlier', '-w', "$d/bin.pl", "$d/lib/T.pm"],
    undef,
    \my $named;
  is(
    [
      $in_dir,
      $kept,
      (stat "$d/bin.pl")[2] & 07777,
      -l "$d/lib/T.pm",
      slurp("$d/elsewhere/T.pm"),
    ],
    ['', "my \$x=1;\n", 0755, T(), "my \$x = 1;\n"],
    'permissions and symbolic links survive --write',
  );
}

sub slurp ($file) {
  open my $fh, '<', $file or die "$file: $!";
  local $/;
  return scalar <$fh>;
}

run3 [$^X, 'script/perlier', '--version'], undef, \my $version;
is($version, "$Perlier::VERSION\n", '--version');

# A ^C reaches the perl that verifies too, and run3, like system, ignores
# it meanwhile: perlier must stop all the same, not report a refusal
is(
  do {
    run3
      [
        $^X,
        (map { "-I$_" } @INC),
        '-MPerlier::Verify',
        '-e',
        'Perlier::Verify::_run([$^X, "-e", "kill INT => \\$\\$"], \\"", \\my $o, \\my $e);' .
          ' print "went on"',
      ],
      \undef,
      \my $out,
      \my $err;
    [$? & 127, $out];
  },
  [2, ''],
  'an interrupted verification interrupts perlier',
);

# A crash is a failed verification, not a reason to stop
is(
  do {
    run3
      [
        $^X,
        (map { "-I$_" } @INC),
        '-MPerlier::Verify',
        '-e',
        'Perlier::Verify::_run([$^X, "-e", "kill SEGV => \\$\\$"], \\"", \\my $o, \\my $e);' .
          ' print "went on"',
      ],
      \undef,
      \my $out,
      \my $err;
    [$? & 127, $out];
  },
  [0, 'went on'],
  'a crashed verification lets perlier go on',
);

done_testing;
