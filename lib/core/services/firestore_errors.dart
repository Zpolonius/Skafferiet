import 'package:cloud_firestore/cloud_firestore.dart';

/// Om [error] er Firestore-fejlen [code]. På web kan typen være pakket ind, så
/// der kigges også på teksten.
bool isFirestoreError(Object error, String code) => error is FirebaseException
    ? error.code == code
    : error.toString().contains('[cloud_firestore/$code]');
