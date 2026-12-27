package Rsnapshot::Config::Directives::Filters;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Path ();
use Rsnapshot::Config::Error ();

# include / exclude / include_file / exclude_file: the rsync filter arguments

our $VERSION = '0.01';

sub _cfg_directive_file_list {
	my ( $state, $kind, $value, $line, $file_line_num ) = @_;

	if ( 0 == Rsnapshot::Path::is_real_local_abs_path($value) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - $kind $value must be a valid absolute path" );
		return 0;
	}

	if ( 1 == Rsnapshot::Path::is_directory_traversal($value) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - Directory traversal attempted in $value" );
		return 0;
	}

	if ( (-e "$value") && (!-f "$value") ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - $kind $value exists, but is not a file" );
		return 0;
	}

	if ( !-r "$value" ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - $kind $value exists, but is not readable" );
		return 0;
	}

	return 1;
}

sub _add_include_file_arg {
	my ( $state, $arg ) = @_;

	my $current = $state->rsync_include_file_args;
	$state->set_rsync_include_file_args( defined $current ? "$current $arg" : $arg );

	return;
}

sub _cfg_directive_include_file {
	my $state = shift(@_);
	my ( $var, $value, $value2, $value3, $line, $file_line_num ) = @_;

	return 0 unless _cfg_directive_file_list( $state, 'include_file', $value, $line, $file_line_num );

	_add_include_file_arg( $state, "--include-from=$value" );
	return 1;
}

sub _cfg_directive_exclude_file {
	my $state = shift(@_);
	my ( $var, $value, $value2, $value3, $line, $file_line_num ) = @_;

	return 0 unless _cfg_directive_file_list( $state, 'exclude_file', $value, $line, $file_line_num );

	_add_include_file_arg( $state, "--exclude-from=$value" );
	return 1;
}

sub _cfg_directive_include {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($state->rsync_include_args)) {
			$state->set_rsync_include_args("--include=$value");
		}
		else {
			$state->rsync_include_args .= " --include=$value";
		}
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

sub _cfg_directive_exclude {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		if (!defined($state->rsync_include_args)) {
			$state->set_rsync_include_args("--exclude=$value");
		}
		else {
			$state->rsync_include_args .= " --exclude=$value";
		}
		$line_syntax_ok = 1;
		return $line_syntax_ok;

	return $line_syntax_ok;
}

1;
