// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'api.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$FoucaEvent {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is FoucaEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'FoucaEvent()';
}


}

/// @nodoc
class $FoucaEventCopyWith<$Res>  {
$FoucaEventCopyWith(FoucaEvent _, $Res Function(FoucaEvent) __);
}


/// Adds pattern-matching-related methods to [FoucaEvent].
extension FoucaEventPatterns on FoucaEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( FoucaEvent_StatusChanged value)?  statusChanged,TResult Function( FoucaEvent_Position value)?  position,TResult Function( FoucaEvent_Duration value)?  duration,TResult Function( FoucaEvent_Ended value)?  ended,TResult Function( FoucaEvent_Error value)?  error,TResult Function( FoucaEvent_Metadata value)?  metadata,required TResult orElse(),}){
final _that = this;
switch (_that) {
case FoucaEvent_StatusChanged() when statusChanged != null:
return statusChanged(_that);case FoucaEvent_Position() when position != null:
return position(_that);case FoucaEvent_Duration() when duration != null:
return duration(_that);case FoucaEvent_Ended() when ended != null:
return ended(_that);case FoucaEvent_Error() when error != null:
return error(_that);case FoucaEvent_Metadata() when metadata != null:
return metadata(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( FoucaEvent_StatusChanged value)  statusChanged,required TResult Function( FoucaEvent_Position value)  position,required TResult Function( FoucaEvent_Duration value)  duration,required TResult Function( FoucaEvent_Ended value)  ended,required TResult Function( FoucaEvent_Error value)  error,required TResult Function( FoucaEvent_Metadata value)  metadata,}){
final _that = this;
switch (_that) {
case FoucaEvent_StatusChanged():
return statusChanged(_that);case FoucaEvent_Position():
return position(_that);case FoucaEvent_Duration():
return duration(_that);case FoucaEvent_Ended():
return ended(_that);case FoucaEvent_Error():
return error(_that);case FoucaEvent_Metadata():
return metadata(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( FoucaEvent_StatusChanged value)?  statusChanged,TResult? Function( FoucaEvent_Position value)?  position,TResult? Function( FoucaEvent_Duration value)?  duration,TResult? Function( FoucaEvent_Ended value)?  ended,TResult? Function( FoucaEvent_Error value)?  error,TResult? Function( FoucaEvent_Metadata value)?  metadata,}){
final _that = this;
switch (_that) {
case FoucaEvent_StatusChanged() when statusChanged != null:
return statusChanged(_that);case FoucaEvent_Position() when position != null:
return position(_that);case FoucaEvent_Duration() when duration != null:
return duration(_that);case FoucaEvent_Ended() when ended != null:
return ended(_that);case FoucaEvent_Error() when error != null:
return error(_that);case FoucaEvent_Metadata() when metadata != null:
return metadata(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( EngineStatus field0)?  statusChanged,TResult Function( BigInt field0)?  position,TResult Function( BigInt field0)?  duration,TResult Function()?  ended,TResult Function( String field0)?  error,TResult Function( TagInfo field0)?  metadata,required TResult orElse(),}) {final _that = this;
switch (_that) {
case FoucaEvent_StatusChanged() when statusChanged != null:
return statusChanged(_that.field0);case FoucaEvent_Position() when position != null:
return position(_that.field0);case FoucaEvent_Duration() when duration != null:
return duration(_that.field0);case FoucaEvent_Ended() when ended != null:
return ended();case FoucaEvent_Error() when error != null:
return error(_that.field0);case FoucaEvent_Metadata() when metadata != null:
return metadata(_that.field0);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( EngineStatus field0)  statusChanged,required TResult Function( BigInt field0)  position,required TResult Function( BigInt field0)  duration,required TResult Function()  ended,required TResult Function( String field0)  error,required TResult Function( TagInfo field0)  metadata,}) {final _that = this;
switch (_that) {
case FoucaEvent_StatusChanged():
return statusChanged(_that.field0);case FoucaEvent_Position():
return position(_that.field0);case FoucaEvent_Duration():
return duration(_that.field0);case FoucaEvent_Ended():
return ended();case FoucaEvent_Error():
return error(_that.field0);case FoucaEvent_Metadata():
return metadata(_that.field0);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( EngineStatus field0)?  statusChanged,TResult? Function( BigInt field0)?  position,TResult? Function( BigInt field0)?  duration,TResult? Function()?  ended,TResult? Function( String field0)?  error,TResult? Function( TagInfo field0)?  metadata,}) {final _that = this;
switch (_that) {
case FoucaEvent_StatusChanged() when statusChanged != null:
return statusChanged(_that.field0);case FoucaEvent_Position() when position != null:
return position(_that.field0);case FoucaEvent_Duration() when duration != null:
return duration(_that.field0);case FoucaEvent_Ended() when ended != null:
return ended();case FoucaEvent_Error() when error != null:
return error(_that.field0);case FoucaEvent_Metadata() when metadata != null:
return metadata(_that.field0);case _:
  return null;

}
}

}

/// @nodoc


class FoucaEvent_StatusChanged extends FoucaEvent {
  const FoucaEvent_StatusChanged(this.field0): super._();
  

 final  EngineStatus field0;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FoucaEvent_StatusChangedCopyWith<FoucaEvent_StatusChanged> get copyWith => _$FoucaEvent_StatusChangedCopyWithImpl<FoucaEvent_StatusChanged>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is FoucaEvent_StatusChanged&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'FoucaEvent.statusChanged(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $FoucaEvent_StatusChangedCopyWith<$Res> implements $FoucaEventCopyWith<$Res> {
  factory $FoucaEvent_StatusChangedCopyWith(FoucaEvent_StatusChanged value, $Res Function(FoucaEvent_StatusChanged) _then) = _$FoucaEvent_StatusChangedCopyWithImpl;
@useResult
$Res call({
 EngineStatus field0
});




}
/// @nodoc
class _$FoucaEvent_StatusChangedCopyWithImpl<$Res>
    implements $FoucaEvent_StatusChangedCopyWith<$Res> {
  _$FoucaEvent_StatusChangedCopyWithImpl(this._self, this._then);

  final FoucaEvent_StatusChanged _self;
  final $Res Function(FoucaEvent_StatusChanged) _then;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(FoucaEvent_StatusChanged(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as EngineStatus,
  ));
}


}

/// @nodoc


class FoucaEvent_Position extends FoucaEvent {
  const FoucaEvent_Position(this.field0): super._();
  

 final  BigInt field0;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FoucaEvent_PositionCopyWith<FoucaEvent_Position> get copyWith => _$FoucaEvent_PositionCopyWithImpl<FoucaEvent_Position>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is FoucaEvent_Position&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'FoucaEvent.position(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $FoucaEvent_PositionCopyWith<$Res> implements $FoucaEventCopyWith<$Res> {
  factory $FoucaEvent_PositionCopyWith(FoucaEvent_Position value, $Res Function(FoucaEvent_Position) _then) = _$FoucaEvent_PositionCopyWithImpl;
@useResult
$Res call({
 BigInt field0
});




}
/// @nodoc
class _$FoucaEvent_PositionCopyWithImpl<$Res>
    implements $FoucaEvent_PositionCopyWith<$Res> {
  _$FoucaEvent_PositionCopyWithImpl(this._self, this._then);

  final FoucaEvent_Position _self;
  final $Res Function(FoucaEvent_Position) _then;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(FoucaEvent_Position(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class FoucaEvent_Duration extends FoucaEvent {
  const FoucaEvent_Duration(this.field0): super._();
  

 final  BigInt field0;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FoucaEvent_DurationCopyWith<FoucaEvent_Duration> get copyWith => _$FoucaEvent_DurationCopyWithImpl<FoucaEvent_Duration>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is FoucaEvent_Duration&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'FoucaEvent.duration(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $FoucaEvent_DurationCopyWith<$Res> implements $FoucaEventCopyWith<$Res> {
  factory $FoucaEvent_DurationCopyWith(FoucaEvent_Duration value, $Res Function(FoucaEvent_Duration) _then) = _$FoucaEvent_DurationCopyWithImpl;
@useResult
$Res call({
 BigInt field0
});




}
/// @nodoc
class _$FoucaEvent_DurationCopyWithImpl<$Res>
    implements $FoucaEvent_DurationCopyWith<$Res> {
  _$FoucaEvent_DurationCopyWithImpl(this._self, this._then);

  final FoucaEvent_Duration _self;
  final $Res Function(FoucaEvent_Duration) _then;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(FoucaEvent_Duration(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class FoucaEvent_Ended extends FoucaEvent {
  const FoucaEvent_Ended(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is FoucaEvent_Ended);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'FoucaEvent.ended()';
}


}




/// @nodoc


class FoucaEvent_Error extends FoucaEvent {
  const FoucaEvent_Error(this.field0): super._();
  

 final  String field0;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FoucaEvent_ErrorCopyWith<FoucaEvent_Error> get copyWith => _$FoucaEvent_ErrorCopyWithImpl<FoucaEvent_Error>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is FoucaEvent_Error&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'FoucaEvent.error(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $FoucaEvent_ErrorCopyWith<$Res> implements $FoucaEventCopyWith<$Res> {
  factory $FoucaEvent_ErrorCopyWith(FoucaEvent_Error value, $Res Function(FoucaEvent_Error) _then) = _$FoucaEvent_ErrorCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$FoucaEvent_ErrorCopyWithImpl<$Res>
    implements $FoucaEvent_ErrorCopyWith<$Res> {
  _$FoucaEvent_ErrorCopyWithImpl(this._self, this._then);

  final FoucaEvent_Error _self;
  final $Res Function(FoucaEvent_Error) _then;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(FoucaEvent_Error(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class FoucaEvent_Metadata extends FoucaEvent {
  const FoucaEvent_Metadata(this.field0): super._();
  

 final  TagInfo field0;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$FoucaEvent_MetadataCopyWith<FoucaEvent_Metadata> get copyWith => _$FoucaEvent_MetadataCopyWithImpl<FoucaEvent_Metadata>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is FoucaEvent_Metadata&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode {
    return Object.hash(runtimeType,field0);
}

@override
String toString() {
    return 'FoucaEvent.metadata(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $FoucaEvent_MetadataCopyWith<$Res> implements $FoucaEventCopyWith<$Res> {
  factory $FoucaEvent_MetadataCopyWith(FoucaEvent_Metadata value, $Res Function(FoucaEvent_Metadata) _then) = _$FoucaEvent_MetadataCopyWithImpl;
@useResult
$Res call({
 TagInfo field0
});




}
/// @nodoc
class _$FoucaEvent_MetadataCopyWithImpl<$Res>
    implements $FoucaEvent_MetadataCopyWith<$Res> {
  _$FoucaEvent_MetadataCopyWithImpl(this._self, this._then);

  final FoucaEvent_Metadata _self;
  final $Res Function(FoucaEvent_Metadata) _then;

/// Create a copy of FoucaEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(FoucaEvent_Metadata(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as TagInfo,
  ));
}


}

// dart format on
