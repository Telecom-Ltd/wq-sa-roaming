//
//  WQSA.h
//  SA roaming tool integrated into WQ Files.
//
//  Drop WQSA.h / WQSA.m into a WQ Files fork and add WQSA.m to the clang
//  source list in build.sh. The module registers its own tab ("SA漫游")
//  at launch and uses WQ Files' existing access layer (wq_grant,
//  wq_rename, wq_delete, wq_chmod_expecting) to swap the carrier-bundle
//  symlinks in one tap. Supports iOS 27.0.1 and later.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The SA roaming screen: status, options, one-tap apply/restore and
/// direct links into system Settings.
UIViewController *wq_sa_controller(void);

NS_ASSUME_NONNULL_END
