#import <Foundation/Foundation.h>
#import <SceneKit/SceneKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 用 ufbx 读取 FBX（二进制 / ASCII），转换为 SceneKit 场景：
/// 节点层级、网格、PBR 材质与贴图（嵌入或外部文件）、SCNSkinner 蒙皮、骨骼动画。
@interface MoonFBXImporter : NSObject

+ (nullable SCNScene *)sceneWithURL:(NSURL *)url error:(NSError **)error;

@end

/// 注册 GLTFKit2 的 Draco 解码插件。返回 Draco 库是否已编译进来。
FOUNDATION_EXTERN BOOL MoonRegisterDracoDecompressor(void);

NS_ASSUME_NONNULL_END
