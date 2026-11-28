import { deviceInfo } from '@kit.BasicServicesKit';
import {
  FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler, MethodChannel,
  MethodResult, StandardMethodCodec
} from '@ohos/flutter_ohos';

export default class CroonRuntimePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;

  getUniqueClassName(): string {
    return 'CroonRuntimePlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(
      binding.getBinaryMessenger(), 'croon/harmonyos', StandardMethodCodec.INSTANCE
    );
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'deviceModel') {
      result.success(deviceInfo.marketName || deviceInfo.productModel);
    } else {
      result.notImplemented();
    }
  }
}
