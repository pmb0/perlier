#: Comments inside expressions
return $Carp::CarpInternal{$package}    ## no critic (ProhibitPackageVars)
    || $package eq __PACKAGE__
    # wrappers compiled into the package
    || $package eq 'My::Patcher';
